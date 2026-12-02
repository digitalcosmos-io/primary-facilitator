# A disposable SSH host standing in for a lab machine: a sudo user with a password, nothing else.
# git and Python are there so that the same host can stand in for a primary that clients reach.
FROM ubuntu:24.04
RUN apt-get update -qq && apt-get install -y -qq openssh-server sudo iproute2 git python3 >/dev/null && mkdir /run/sshd \
 && useradd -m -s /bin/bash -G sudo agent && echo 'agent:test pass-w0rd' | chpasswd
CMD ["/usr/sbin/sshd", "-D", "-e"]
