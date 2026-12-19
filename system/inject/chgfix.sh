#!/system/bin/sh
# 在 init 的 on post-fs-data 阶段(/data 已挂载、zygote 未启动)修复 SettingsProvider 的全局设置，
# 保证 system_server 启动时 charging_started_sound 非 null，避免 Notifier 的 Uri.parse(null) NPE。
LOG=/data/local/tmp/chgfix.log
F=/data/system/users/0/settings_global.xml
SRC='file:///system/media/audio/ui/ChargingStarted.ogg'
BID=$(getprop ro.build.id)
[ -z "$BID" ] && BID=RQ3A.211001.001

log() { echo "$(date +%H:%M:%S) $*" >> "$LOG"; }

# 最多等 3 秒让文件出现，绝不死等
n=0
while [ ! -f "$F" ] && [ "$n" -lt 6 ]; do sleep 0.5; n=$((n+1)); done
[ -f "$F" ] || { log "SKIP 无 $F"; exit 0; }

ok=1
grep -q "name=\"charging_started_sound\" value=\"$SRC\"" "$F" || ok=0
grep -q 'name="charging_sounds_enabled" value="0"' "$F" || ok=0
grep -q 'name="database_creation_buildid"' "$F" || ok=0
[ "$ok" -eq 1 ] && { log "OK 无需修改"; exit 0; }

cp -f "$F" "$F.chgfix.bak" 2>/dev/null

awk -v src="$SRC" -v bid="$BID" '
{
  if ($0 ~ /<setting [^>]*name="charging_started_sound"/) {
    print "  <setting id=\"9001\" name=\"charging_started_sound\" value=\"" src "\" package=\"android\" preserve_in_restore=\"true\" />"
    s=1; next
  }
  if ($0 ~ /<setting [^>]*name="charging_sounds_enabled"/) {
    print "  <setting id=\"9002\" name=\"charging_sounds_enabled\" value=\"0\" package=\"android\" preserve_in_restore=\"true\" />"
    e=1; next
  }
  if ($0 ~ /<setting [^>]*name="database_creation_buildid"/) {
    print "  <setting id=\"9003\" name=\"database_creation_buildid\" value=\"" bid "\" package=\"android\" preserve_in_restore=\"true\" />"
    b=1; next
  }
  if ($0 ~ /<\/settings>/) {
    if (!s) print "  <setting id=\"9001\" name=\"charging_started_sound\" value=\"" src "\" package=\"android\" preserve_in_restore=\"true\" />"
    if (!e) print "  <setting id=\"9002\" name=\"charging_sounds_enabled\" value=\"0\" package=\"android\" preserve_in_restore=\"true\" />"
    if (!b) print "  <setting id=\"9003\" name=\"database_creation_buildid\" value=\"" bid "\" package=\"android\" preserve_in_restore=\"true\" />"
    print; next
  }
  { print }
}' "$F" > "$F.new" 2>/dev/null

if [ -s "$F.new" ] && grep -q '</settings>' "$F.new"; then
  chown system:system "$F.new" 2>/dev/null
  chmod 600 "$F.new" 2>/dev/null
  mv -f "$F.new" "$F"
  sync
  log "PATCHED s=$(grep -c 'charging_started_sound' "$F") entries=$(grep -c '<setting' "$F")"
else
  rm -f "$F.new"
  log "FAIL 未写入(保留原文件)"
fi
exit 0
