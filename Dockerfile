FROM python:3.12-alpine

ARG ANSIBLE_CORE_VERSION=2.16.9
ARG ANSIBLE_LINT_VERSION=24.7.0
ARG KUBECTL_VERSION=v1.30.2
ARG HELM_VERSION=v3.15.2

RUN apk add --no-cache \
    bash \
    curl \
    git \
    openssh-client \
    rsync \
    sshpass \
    tar \
    gzip

RUN pip install --no-cache-dir \
    "ansible-core==${ANSIBLE_CORE_VERSION}" \
    "ansible-lint==${ANSIBLE_LINT_VERSION}"

COPY requirements.yml /tmp/requirements.yml
RUN ansible-galaxy collection install -r /tmp/requirements.yml

RUN curl -Lo /usr/local/bin/kubectl \
    "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
    && chmod +x /usr/local/bin/kubectl

RUN curl -fsSL "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" \
    | tar xz --strip-components=1 -C /usr/local/bin linux-amd64/helm \
    && chmod +x /usr/local/bin/helm

WORKDIR /ansible

ENTRYPOINT ["ansible-playbook"]
