#!/bin/sh
# ds-wait-gpu.sh <GPU UUID>: waits up to 10 minutes until the NVIDIA CDI spec lists the GPU, so `docker run --device
# nvidia.com/gpu=<UUID>` can resolve it. At boot the spec in /var/run/cdi (a tmpfs) is written by
# nvidia-cdi-refresh.service, which runs after multi-user.target (about 2 minutes after boot on 22 Nov 2026).
g="$1"
[ -n "$g" ] || { echo "ds-wait-gpu: no GPU given" >&2; exit 1; }
i=0
while [ $i -lt 120 ]; do
  if grep -qs -- "$g" /var/run/cdi/*.yaml /etc/cdi/*.yaml; then
    [ $i -gt 0 ] && echo "ds-wait-gpu: CDI entry for the GPU found after $((i * 5)) s"
    exit 0
  fi
  i=$((i + 1)); sleep 5
done
echo "ds-wait-gpu: no CDI entry for $g after 10 minutes" >&2
exit 1
