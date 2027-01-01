# The offline labs' tools for a Mac, built there by `cloud-lab --setup`.
# The image's name contains this file's checksum, so a change here asks for a
# new setup. Helm is the version cloud_lab.py pins for Linux.
FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979 AS downloads
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl
RUN set -eu; \
	case "$(dpkg --print-architecture)" in \
	amd64) \
		kubectl=1926169e7cc6b4db41157ea544fb523ef2bf610602d2685839e5628fea9c6cdd; \
		helm=02ce9722d541238f81459938b84cf47df2fdf1187493b4bfb2346754d82a4700 ;; \
	arm64) \
		kubectl=221b7e17e75568a6b65f8c73e8c2db5392784c0083328b83e9c80e603817eee0; \
		helm=5db45e027cc8de4677ec869e5d803fc7631b0bab1c1eb62ac603a62d22359a43 ;; \
	*) echo 'Unsupported architecture' >&2; exit 1 ;; \
	esac; \
	arch="$(dpkg --print-architecture)"; \
	get() { curl -fsSL --retry 3 --connect-timeout 15 --max-time 300 "$1" -o "$2"; echo "$3  $2" | sha256sum -c -; }; \
	get "https://dl.k8s.io/release/v1.38.0/bin/linux/$arch/kubectl" /kubectl "$kubectl"; \
	get "https://get.helm.sh/helm-v4.1.3-linux-$arch.tar.gz" /helm.tar.gz "$helm"; \
	tar -xzf /helm.tar.gz -C / --strip-components=1 "linux-$arch/helm"; \
	chmod 755 /kubectl /helm

FROM debian:trixie-slim@sha256:faa19aad47c2bab02ff384beff2e98af8a452d6a089015a639b502e123d48979
RUN apt-get update && apt-get install -y --no-install-recommends jq nano python3 shellcheck \
	&& rm -rf /var/lib/apt/lists/*
COPY --from=downloads /kubectl /usr/bin/kubectl
COPY --from=downloads /helm /tools/helm
