#!/bin/bash
# ds-stack.sh: writes /run/deepseek-derpseek/stack.json, a record of what serves the model right now (running image,
# the engine's exact start command, settings files, weights). The forwarder adds its own code and settings hashes and
# serves it as GET /stack and as the metric dsfwd_stack_info. Called by ds-ready.sh once the engine is ready.
set -u
C=deepseek-derpseek; E=/etc/deepseek-derpseek; OUT=/run/deepseek-derpseek/stack.json
M=$(. $E/unit.env; echo "$MODEL")
img=$(docker inspect $C --format '{{.Image}}'); tag=$(docker inspect $C --format '{{.Config.Image}}')
started=$(docker inspect $C --format '{{.State.StartedAt}}')
cmd=$(docker exec $C sh -c 'tr "\0" " " < /proc/1/cmdline' | sha256sum | cut -d' ' -f1)
rev=$(head -qn1 "$M"/.cache/huggingface/download/*.metadata 2>/dev/null | sort -u | tr '\n' ' ')
tok=$(sha256sum "$M/tokenizer.json" | cut -d' ' -f1)
eng=$(sha256sum $E/engine.env | cut -d' ' -f1); unit=$(sha256sum $E/unit.env | cut -d' ' -f1)
mkdir -p /run/deepseek-derpseek
python3 -I - "$img" "$tag" "$started" "$cmd" "$rev" "$tok" "$eng" "$unit" > $OUT.new <<'EOF'
import json, sys
k = ["image_id", "image_tag", "engine_started", "engine_cmdline_sha256", "weights_revision", "tokenizer_sha256",
     "engine_env_sha256", "unit_env_sha256"]
print(json.dumps(dict(zip(k, (a.strip() for a in sys.argv[1:]))), indent=1))
EOF
chmod 0644 $OUT.new && mv -f $OUT.new $OUT
echo "ds-stack: $(tr -d '\n ' < $OUT | cut -c1-240)"
