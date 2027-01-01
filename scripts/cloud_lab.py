"""Start a disposable offline Kubernetes, Helm, EKS or GKE exercise."""

import argparse
import datetime as dt
import hashlib
import json
import os
import random
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from shlex import quote

SYSTEM = ("/usr/bin", "/usr/lib", "/usr/lib64", "/usr/share")
HELM = Path.home() / ".cache/dotfiles/cloud-lab/helm"
ON_MAC = sys.platform == "darwin"
CONTAINER = ("/bin/bash", str(Path(__file__).with_name("lab_container.sh")))
HELM_SHA256 = "495480acb8eac352f544fbbc5dcc4fb945508587f9a97cc0150463608f2ef5d1"


def has_helm():
    if ON_MAC:
        return True  # In the lab's image, which a checksum pins.
    if (
        HELM.parent.is_symlink()
        or HELM.is_symlink()
        or not HELM.is_file()
        or not os.access(HELM, os.X_OK)
    ):
        return False
    digest = hashlib.sha256()
    try:
        with HELM.open("rb") as binary:
            for chunk in iter(lambda: binary.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError:
        return False
    return digest.hexdigest() == HELM_SHA256


POD = """apiVersion: v1
kind: Pod
metadata:
  name: orders-1
  labels:
    app: orders
spec:
  containers:
    - name: orders
      image: example.invalid/orders:1
      ports:
        - name: http
          containerPort: 8080
"""
SERVICE = """apiVersion: v1
kind: Service
metadata:
  name: orders
spec:
  selector:
    app: orders
  ports:
    - port: 80
      targetPort: 9000
"""


@dataclass(frozen=True)
class Exercise:
    title: str
    scenario: str
    files: dict[str, str]
    edit: str
    broken: str
    answers: tuple[str, ...]
    hint: str
    result: str


GKE_POOL = "principal://iam.googleapis.com/projects/123456789012/locations/global/workloadIdentityPools/orders-lab.svc.id.goog/subject"
NODE_DOMAIN = "orders-lab.iam.gserviceaccount.com"


EXERCISES = {
    "ports": Exercise(
        "Service port mapping",
        "The Ready Pod listens on 8080. Clients use orders:80 but connections fail. Keep the client port.",
        {"pod.yaml": POD, "service.yaml": SERVICE},
        "service.yaml",
        "targetPort: 9000",
        ("8080", "http"),
        "Which port is the server listening on inside the Pod?",
        "Service port 80 forwards to {} on the selected Pod (TCP 8080).",
    ),
    "selectors": Exercise(
        "Service selectors",
        "Both Pods are Ready. The Service has no endpoints. Route traffic only to green and keep the app selector.",
        {
            "pods.txt": "NAME           READY  LABELS\norders-blue    1/1    app=orders,track=blue\norders-green   1/1    app=orders,track=green\n",
            "service.yaml": SERVICE.replace(
                "app: orders", "app: orders\n    track: stable"
            ).replace("9000", "8080"),
        },
        "service.yaml",
        "track: stable",
        ("green",),
        "Which Pod satisfies every selector at the same time?",
        "Only orders-green matches both app and track. Check ready EndpointSlices before testing traffic.",
    ),
    "readiness": Exercise(
        "Readiness during rollout",
        "An old replica still serves requests. The new Pod is Running but unready. Fix its readiness path and keep liveness unchanged.",
        {
            "events.txt": "Readiness probe failed: HTTP 404. Restarts: 0.\nServer routes: /live checks process health, /ready checks dependencies. Both return 200 now.\n",
            "pod.yaml": POD
            + """      livenessProbe:
        httpGet:
          path: /live
          port: http
      readinessProbe:
        httpGet:
          path: /missing
          port: http
""",
        },
        "pod.yaml",
        "path: /missing",
        ("/ready",),
        "Which handler checks that the Pod can serve requests?",
        "Readiness now checks dependencies. Verify the new Pod becomes Ready and rollout completes.",
    ),
    "kube-pull": Exercise(
        "Kubernetes private registry after a namespace move",
        "Orders moved from blue to green. New Pods show ImagePullBackOff. "
        "Use an existing pull Secret without changing the image or namespace.",
        {
            "events.txt": """Pod green/orders-1. Container waiting, no application logs.
FailedToRetrieveImagePullSecret: unable to retrieve blue-pull.
Pull from registry.example.invalid/orders:1 failed: unauthorized.
Image exists. No node credentials or other pull credentials are available.
""",
            "inventory.txt": """Synthetic Secret metadata. Registry entries are valid for the listed host.
NAMESPACE  NAME           TYPE                          REGISTRY
blue       blue-pull      kubernetes.io/dockerconfigjson registry.example.invalid
green      green-pull     kubernetes.io/dockerconfigjson registry.example.invalid
green      green-reports  kubernetes.io/dockerconfigjson reports.example.invalid
""",
            "deployment.yaml": """# Deployment excerpt
metadata:
  name: orders
  namespace: green
spec:
  template:
    spec:
      imagePullSecrets:
        - name: blue-pull
      containers:
        - name: orders
          image: registry.example.invalid/orders:1
""",
        },
        "deployment.yaml",
        "name: blue-pull",
        ("green-pull",),
        "Which entry matches both the Pod namespace and the image registry?",
        "The Pod template references the matching pull Secret. Verify a fresh pull and readiness in green.",
    ),
    "helm": Exercise(
        "Helm values override",
        "The app listens on 8080. Default installs work. Applying override.yaml breaks traffic. Preserve client port 80 and the chart defaults.",
        {
            "chart/Chart.yaml": "apiVersion: v2\nname: orders\nversion: 0.1.0\n",
            "chart/values.yaml": "service:\n  port: 80\n  targetPort: 8080\n",
            "chart/templates/service.yaml": SERVICE.replace(
                "port: 80", "port: {{ .Values.service.port }}"
            ).replace("9000", "{{ .Values.service.targetPort }}"),
            "override.yaml": "service:\n  targetPort: 9000\n",
        },
        "override.yaml",
        "targetPort: 9000",
        ("8080",),
        "Which value wins when the override and default define the same key?",
        "The override now agrees with the listener. Compare the effective Service with the default.",
    ),
    "eks": Exercise(
        "EKS Pod Identity and S3",
        "An Orders rollout on EKS managed EC2 nodes pulls its image and starts. "
        "The app cannot read its daily S3 report. Use the existing Pod Identity association. "
        "Change only the Deployment's Pod template.",
        {
            "evidence.txt": """Cluster orders-lab, namespace green. Pod Identity Agent healthy.
Pod Identity association: green/report-reader -> orders-report-role.
The role can read reports/daily.csv only. Both service accounts exist.
Pod uses a supported AWS SDK with the default chain. No alternate credentials.
Image pull succeeded. App log: unable to locate credentials.
""",
            "deployment.yaml": """# Deployment excerpt
metadata:
  name: orders
  namespace: green
spec:
  template:
    spec:
      serviceAccountName: default
""",
        },
        "deployment.yaml",
        "serviceAccountName: default",
        ("report-reader",),
        "Which service account in green has the association? Who pulled the image?",
        "The Pod now matches the association. Verify the new Pod's caller role, a successful daily report read and denial for a restricted report.",
    ),
    "eks-pull": Exercise(
        "EKS rollout stalled at ECR image pull",
        "New Pods on EKS managed EC2 nodes show ImagePullBackOff. "
        "Replace one unnecessary action in the worker role's policy excerpt. "
        "Keep the repository scope and avoid wildcards.",
        {
            "events.txt": """Same-account private ECR repository orders. Image tag verified.
Worker role orders-nodes can authenticate, check layer availability and fetch the manifest.
Denied action on orders: ecr:GetDownloadUrlForLayer. No other applicable grants or denies.
Container has not started. The app's Pod Identity role reads S3 reports.
""",
            "node-policy.yaml": """# One IAM statement from the orders-nodes role
Effect: Allow
Action: ecr:DescribeImages
Resource: arn:aws:ecr:us-east-1:123456789012:repository/orders
""",
        },
        "node-policy.yaml",
        "Action: ecr:DescribeImages",
        ("ecr:GetDownloadUrlForLayer",),
        "After fetching the manifest, what does the worker need to download the missing layer?",
        "The node role has the missing layer permission. Verify a fresh pull and rollout, then confirm access to unrelated repositories remains denied.",
    ),
    "gke": Exercise(
        "GKE workload identity and Cloud Storage",
        "Orders moved from blue to green on GKE Standard. Its new Pod starts but gets a 403 reading a Cloud Storage report. "
        "Retarget the dedicated bucket binding to the new workload. The old namespace is retired.",
        {
            "evidence.txt": """Workload Identity Federation for GKE enabled. Direct resource access.
The cluster project and pool are unchanged. Pod namespace: green. Kubernetes service account: reporter.
Audit evidence: storage.objects.get denied to the subject ns/green/sa/reporter.
Bucket orders-reports has one relevant binding. No other grants or denies.
""",
            "binding.yaml": f"""# Bucket IAM binding excerpt
role: roles/storage.objectViewer
members:
  - {GKE_POOL}/ns/blue/sa/reporter
""",
        },
        "binding.yaml",
        f"- {GKE_POOL}/ns/blue/sa/reporter",
        (f"{GKE_POOL}/ns/green/sa/reporter",),
        "Compare the namespace and service account in the audit subject with the member suffix.",
        "The bucket binding names the green workload. Verify its report read and confirm the retired subject has no remaining access.",
    ),
    "gke-pull": Exercise(
        "GKE node pool and Artifact Registry",
        "A GKE Standard rollout stalls after a node pool replacement. "
        "Retarget the repository's reader binding to the active pool. The old pool has been retired.",
        {
            "events.txt": f"""Pod waiting: ImagePullBackOff. No imagePullSecrets. Image tag exists.
Artifact Registry orders: download denied to orders-nodes@{NODE_DOMAIN}.
New pool node service account: orders-nodes@{NODE_DOMAIN} (active, cloud-platform scope).
The Pod's Kubernetes service account reporter reads Cloud Storage after startup.
""",
            "repository.yaml": f"""# Artifact Registry repository IAM binding excerpt
role: roles/artifactregistry.reader
members:
  - serviceAccount:old-nodes@{NODE_DOMAIN}
""",
        },
        "repository.yaml",
        f"- serviceAccount:old-nodes@{NODE_DOMAIN}",
        (f"serviceAccount:orders-nodes@{NODE_DOMAIN}",),
        "Which account fetches the image before the app starts?",
        "The new node service account has repository read access in the fixture. Verify a fresh pull on that pool and check the rollout reaches Ready.",
    ),
}


# The first value is the correct choice for the verification step.
VERIFICATION = {
    "ports": (
        2,
        "Call the Pod directly on 8080.",
        "Send a request through orders:80 and check the response.",
    ),
    "selectors": (
        1,
        "Check ready endpoints include green and exclude blue.",
        "Confirm both Pods remain Ready.",
    ),
    "readiness": (
        2,
        "Confirm the old replica can still answer.",
        "Check the new replica becomes Ready and the rollout completes.",
    ),
    "kube-pull": (
        2,
        "Confirm an existing replica in blue can serve traffic.",
        "Verify a new Pod in green pulls the uncached image and becomes Ready.",
    ),
    "helm": (
        1,
        "Render with the override and compare both Service ports.",
        "Render only the default values.",
    ),
    "eks": (
        2,
        "Verify that the image pulled successfully.",
        "Verify the new Pod caller and test both allowed and restricted reads.",
    ),
    "eks-pull": (
        1,
        "Pull an uncached layer on the worker and verify rollout.",
        "Check the app role can read its S3 report.",
    ),
    "gke": (
        1,
        "Test green access and confirm the old subject remains denied.",
        "Check the old Pod logs for a successful image pull.",
    ),
    "gke-pull": (
        2,
        "Read an object with the workload identity.",
        "Verify a fresh image pull on the replacement node pool.",
    ),
}


def daily(include_gke):
    review = Path.home() / ".codex/skills/cloud-coach/scripts/review.py"
    command = [sys.executable, "-I", str(review), "next"]
    if include_gke:
        command.append("--include-gke")
    try:
        result = subprocess.run(command, capture_output=True, timeout=5, check=True)
        item = json.loads(result.stdout)
        if not isinstance(item, dict):
            raise TypeError
        if item.get("caught_up") is True:
            due = dt.date.fromisoformat(item["next_due"])
            print(
                f"Caught up. Next review {due}. Try cloud-lab random for unscored practice."
            )
            return None
        topic, level = item["topic"], item["level"]
        allowed = ("ports", "selectors", "readiness", "eks") + (
            ("gke",) if include_gke else ()
        )
        if (
            topic not in allowed
            or type(level) is not int
            or level not in (1, 2, 3)
            or item.get("ready") is not True
        ):
            raise ValueError
    except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError):
        raise SystemExit(
            "Cloud Coach schedule unavailable. Try cloud-lab random for unscored practice."
        ) from None
    if level == 2:
        topic = {"ports": "helm", "eks": "eks-pull", "gke": "gke-pull"}.get(
            topic, topic
        )
    return topic, level


def coach(case, level):
    evidence = "\n".join(f"{name}\n{content}" for name, content in case.files.items())
    focus = (
        f"Level {level}. "
        + {
            1: "Offer a file-level hint if needed. ",
            2: "Let me locate the faulty value without hints unless requested. ",
            3: "Ask me to rule out an alternative explanation and defend a verification test. ",
        }[level]
    )
    if case.title.startswith(("EKS ", "GKE ")):
        focus += "Ask which identity acted, what access it needs and how to test the boundary. Use only this fictional evidence. "
    return (
        "Cloud Coach, use this synthetic snapshot for unscored practice. "
        "Do not access or update my review schedule. Ask for my diagnosis, evidence and "
        "verification plan. Wait for my attempt before giving one hint at a time. "
        + focus
        + "Finish with a variation.\n\n"
        + case.scenario
        + "\n\n"
        + evidence
    )


CHECK = r"""
import re
import subprocess
import sys
from pathlib import Path

root = Path("/lab")
try:
    source = (root / edit).read_text().rstrip()
    if any((root / name).read_text() != text for name, text in files.items() if name != edit):
        sys.exit("Invalid edit. Keep the other supplied files unchanged.")
except (OSError, UnicodeError):
    sys.exit("Invalid files. Restart the lab to restore the originals.")
original = files[edit].rstrip()
if source == original:
    sys.exit("Try again. " + (hint if level == 1 else "The fixture is unchanged."))
before, after = original.split(broken)
prefix = before + broken.split(" ", 1)[0]
pattern = re.escape(prefix) + r" +(" + "|".join(map(re.escape, answers)) + r")(?: +#[^\n]*)?" + re.escape(after)
match = re.fullmatch(pattern, source)
if not match:
    sys.exit("Invalid edit. " + ("Change only the value on the " + broken + " line." if level == 1 else "Check the evidence and change one value."))
if level == 3:
    correct, first, second = verification
    if sys.argv[1:] != [str(correct)]:
        print("Which test would establish recovery?")
        print("  check 1  " + first)
        print("  check 2  " + second)
        sys.exit("Choose a test that covers the original failure.")
if edit == "override.yaml":
    if Path("/tools/helm").exists():
        rendered = subprocess.run(
            ["/tools/helm", "template", "orders", "./chart", "-f", "override.yaml"],
            cwd=root, capture_output=True, text=True, timeout=15, check=False
        )
        if rendered.returncode or "    - port: 80\n      targetPort: 8080\n" not in rendered.stdout:
            sys.exit("Helm render failed or the expected Service ports were missing.")
        print("Helm rendered the expected Service ports.")
    else:
        print("Static check only. Helm is unavailable.")
print("Solved. " + result.format(match[1]))
"""


def setup(topic, level, render):
    case = EXERCISES[topic]
    listing = " ".join(case.files)
    readme = (
        f"Orders API | Level {level} | {case.title}\n{case.scenario}\n\n"
        f"  cat {listing}\n"
        + (
            f"  nano {case.edit}    Change one value only\n"
            if level == 1
            else "  Find and edit one faulty value.\n"
        )
        + (
            "  After repair, choose a verification test with check 1 or check 2.\n"
            if level == 3
            else ""
        )
    )
    if case.edit == "override.yaml":
        readme += (
            "  helm template orders ./chart -f override.yaml\n"
            if render
            else "  Static check only. Helm is unavailable.\n"
        )
    readme += (
        "  check    Test the repair\n  coach    Print the original case for Cloud Coach\n"
        "  exit     Discard the session\n\nOffline practice. No cluster or AI connection.\n"
    )
    checker = (
        "#!/usr/bin/python3 -I\n"
        + "".join(f"{key} = {value!r}\n" for key, value in vars(case).items())
        + f"level = {level}\nverification = {VERIFICATION[topic]!r}\n"
        + CHECK
    )
    files = {
        **case.files,
        "README": readme,
        ".codex/AGENTS.md": "Offline Orders exercise. Use only the supplied files. Do not contact a cluster.\n",
        "bin/check": checker,
        "bin/coach": "#!/bin/bash\nprintf '%s\\n' " + quote(coach(case, level)) + "\n",
    }
    lines = ["mkdir .codex bin"]
    if case.edit == "override.yaml":
        lines.append("mkdir -p chart/templates")
    for name, content in files.items():
        lines.append(f"printf '%s' {quote(content)} > {quote(name)}")
    lines.append("chmod +x bin/check bin/coach")
    return "\n".join(lines) + "\n"


VERIFY = r"""
[[ $(readlink /proc/self/ns/net) != "$1" && ! -e "$2" && ! -e "$3/AGENTS.md" ]]
[[ ! -e /mnt/c && ! -e /run/docker.sock && ! -e /proc/self/fd/9 ]]
[[ ! -v AWS_PROFILE && ! -v SSH_AUTH_SOCK && ! -v KUBECONFIG && ! -v CLOUD_TEST_ROOT ]]
[[ $CODEX_HOME == /lab/.codex && $HOME == /lab && $PWD == /lab ]]
python3 -I -c 'import socket,sys; sys.exit(any(n != "lo" for _,n in socket.if_nameindex()))'
/tools/codex mcp list --json > /tmp/servers
/tools/codex debug prompt-input LAB_PROBE > /tmp/prompt
python3 -I - <<'END'
import json
from pathlib import Path
if json.loads(Path("/tmp/servers").read_text()) != []:
    raise SystemExit("Unexpected MCP registration")
prompt = str(json.loads(Path("/tmp/prompt").read_text()))
guide = Path("/lab/.codex/AGENTS.md").read_text().strip()
if guide not in prompt or "LAB_PROBE" not in prompt or "HOST_" in prompt:
    raise SystemExit("Unexpected prompt context")
print("Offline checks passed. Lab guide present, host markers absent, no MCP servers.")
END
"""

INTERACTIVE = """
cat README
exec /usr/bin/script -qec 'PS1="[orders lab] \\w > " exec /bin/bash --noprofile --norc -i' /dev/null
"""


def main():
    parser = argparse.ArgumentParser(
        prog="cloud-lab", description=__doc__, allow_abbrev=False
    )
    parser.add_argument(
        "topic",
        choices=(*EXERCISES, "daily", "random"),
        nargs="?",
        default="ports",
        help="daily uses Cloud Coach, random ignores progress",
    )
    parser.add_argument(
        "--level",
        type=int,
        choices=(1, 2, 3),
        help="guided, independent, or verify (named or random exercises)",
    )
    parser.add_argument(
        "--include-gke",
        action="store_true",
        help="include GKE in daily or random practice",
    )
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument(
        "--preview", action="store_true", help="show isolation settings and exit"
    )
    modes.add_argument(
        "--verify",
        action="store_true",
        help="check offline Codex context and isolation",
    )
    modes.add_argument(
        "--setup",
        action="store_true",
        help="on a Mac: build the lab's container image, once, while online",
    )
    modes.add_argument("--list", action="store_true", help="list exercises")
    modes.add_argument(
        "--coach", action="store_true", help="print an unscored Cloud Coach prompt"
    )
    args = parser.parse_args()
    if args.list:
        for key, exercise in EXERCISES.items():
            print(f"{key:12} {exercise.title}")
        return 0
    if args.setup:
        if ON_MAC:
            return subprocess.run([*CONTAINER, "setup"], check=False).returncode
        print("No setup is needed here. The lab uses Bubblewrap.")
        return 0
    if args.verify and ON_MAC:
        parser.error("--verify checks Codex on Linux. It is not available on a Mac.")
    topic, level = args.topic, args.level or 1
    if args.include_gke and topic not in ("daily", "random"):
        parser.error("--include-gke applies to daily or random practice")
    if topic == "daily":
        if args.level is not None:
            parser.error(
                "daily follows Cloud Coach. Choose an exercise or random to set --level."
            )
        selection = daily(args.include_gke)
        if selection is None:
            return 0
        topic, level = selection
    elif topic == "random":
        topic = random.choice(
            [
                name
                for name in EXERCISES
                if args.include_gke or not name.startswith("gke")
            ]
        )
    case = EXERCISES[topic]
    if args.coach:
        print(coach(case, level))
        return 0
    render = topic == "helm" and has_helm()

    if args.preview:
        print(f"Unscored practice | cloud-lab {topic} --level {level}")
        print(f"{case.title} | offline | MCP: none | no host project or home")
        if ON_MAC:
            print("Read-only: a container without network, in Docker's virtual machine")
        else:
            print("Read-only:", *SYSTEM)
        if topic == "helm":
            print(
                "Helm render enabled (read-only /tools/helm)"
                if render
                else "Static check only"
            )
        print(
            "Disposable: /lab /tmp | private /dev /proc | Codex binary only for --verify"
        )
        return 0

    if not args.verify and not (sys.stdin.isatty() and sys.stdout.isatty()):
        parser.error("Open an interactive terminal or use --preview or --verify.")
    if ON_MAC:
        lab = setup(topic, level, render) + INTERACTIVE
        return subprocess.run(
            [*CONTAINER, "run", "bash", "-euc", lab], check=False
        ).returncode
    env = {
        "HOME": "/lab",
        "CODEX_HOME": "/lab/.codex",
        "PATH": "/lab/bin:/tools:/usr/bin:/bin",
        "LANG": "C.UTF-8",
        "TERM": "xterm-256color",
        "HISTFILE": "/dev/null",
        "SHELL": "/bin/bash",
    }
    command = [
        "/usr/bin/bwrap",
        "--unshare-all",
        "--die-with-parent",
        "--new-session",
        "--cap-drop",
        "ALL",
    ]
    for path in SYSTEM:
        command.extend(["--ro-bind", path, path])
    for name in ("bin", "lib", "lib64"):
        command.extend(["--symlink", f"usr/{name}", f"/{name}"])
    command.extend(
        [
            "--dev",
            "/dev",
            "--proc",
            "/proc",
            "--tmpfs",
            "/tmp",
            "--tmpfs",
            "/lab",
            "--chdir",
            "/lab",
        ]
    )
    if render:
        command.extend(["--ro-bind", str(HELM), "/tools/helm"])
    init = setup(topic, level, render)
    if args.verify:
        binary = Path.home() / ".local/bin/codex"
        if not binary.is_file() or not os.access(binary, os.X_OK):
            parser.error("--verify requires standalone Codex at ~/.local/bin/codex.")
        binary = binary.resolve(strict=True)
        command.extend(["--ro-bind", str(binary), "/tools/codex"])
        command.extend(
            [
                "--",
                "/usr/bin/timeout",
                "50",
                "bash",
                "-euc",
                init + VERIFY,
                "verify",
                os.readlink("/proc/self/ns/net"),
                str(Path.home()),
                str(Path.cwd()),
            ]
        )
    else:
        command.extend(["--", "bash", "-euc", init + INTERACTIVE])
    return subprocess.run(
        command, env=env, stdin=subprocess.DEVNULL if args.verify else None, check=False
    ).returncode


if __name__ == "__main__":
    try:
        sys.exit(main())
    except OSError as error:
        sys.exit(f"Cannot start offline lab: {error.strerror}")
