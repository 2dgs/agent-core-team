#!/usr/bin/env bash
# Прогон install.ps1 в песочнице: домашняя папка и копия репозитория во временной папке,
# реальный ~/.zcode не затрагивается. Запуск из Git Bash: bash tests/t_install.sh

set -u
REPO="$(cd "$(dirname "$0")/.." && pwd)"
WIN_REPO="$(cygpath -w "$REPO")"
PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { # check <имя> <условие-строка>
  if eval "$2" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi
}

ps_install() { # в домашнюю папку $HOME_DIR; возвращает код выхода, вывод — в $OUT
  OUT="$(powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$SRC_WIN/install.ps1" \
        -Source "$SRC_WIN" -TargetHome "$(cygpath -w "$HOME_DIR")" "$@" 2>&1)"
  local rc=$?
  echo "$OUT" > "$OUT_FILE"
  return $rc
}

new_home() {
  HOME_DIR="$(mktemp -d "${TMPDIR:-/tmp}/act-home-XXXXXX")"
  A="$HOME_DIR/.zcode/agents"
  M="$HOME_DIR/.zcode/AGENTS.md"
  OUT_FILE="$HOME_DIR/out.txt"
}

fresh_source() {
  SRC="$(mktemp -d "${TMPDIR:-/tmp}/act-src-XXXXXX")"
  cp -r "$REPO/agents" "$REPO/install.ps1" "$REPO/models.json" "$REPO/AGENTS.template.md" "$SRC/"
  SRC_WIN="$(cygpath -w "$SRC")"
}

count_agents() { ls "$A" 2>/dev/null | wc -l | tr -d ' '; }

echo "== 1. чистая установка ядра"
fresh_source; new_home
ps_install; code=$?
check "exit 0" "[ $code -eq 0 ]"
check "8 агентов ядра" "[ \"\$(count_agents)\" -eq 8 ]"
check "AGENTS.md с маркерами" "grep -q 'agent-core-team:start' '$M' && grep -q 'agent-core-team:end' '$M'"
check "нет шаблонных placeholder" "! grep -rq '{{' '$A' '$M'"
check "модель подставлена" "grep -q 'model: \"account:zai-individual-coding-plan/GLM-5.3-Flash\"' '$A/litehelper.md'"
check "уровень мысли подставлен" "grep -q 'thoughtLevel: high' '$A/architect.md'"
check "tools перенесены" "grep -q '^tools: Read, Grep, Glob' '$A/reviewer.md'"
check "нет tier в установленном файле" "! grep -q '^tier:' '$A/reviewer.md'"
check "таблица маршрутов собрана" "grep -q 'Архитектура.*Architect' '$M'"
check "правило про локальную модель" "grep -q 'Локальные агенты.*нет MiniTask, Researcher' '$M'"
check "манифест записан" "[ -f \"\$HOME_DIR/.zcode/agent-core-team.manifest.json\" ]"
check "тело промпта сохранено" "grep -q 'Ты — архитектор проекта' '$A/architect.md'"

echo "== 2. повторная установка — без изменений и без бэкапа"
b1="$(find "$HOME_DIR/.zcode/backup" -type f 2>/dev/null | wc -l)"
ps_install; code=$?
check "exit 0" "[ $code -eq 0 ]"
check "ничего не перезаписано" "! grep -q 'записан.*agents' \"\$OUT_FILE\""
check "бэкапов не прибавилось" "[ \"\$(find \"\$HOME_DIR/.zcode/backup\" -type f 2>/dev/null | wc -l)\" -eq $b1 ]"

echo "== 3. -Check ничего не пишет"
new_home
ps_install -Check -Packs all; code=$?
check "exit 0" "[ $code -eq 0 ]"
check "папки agents нет" "[ ! -e '$A' ]"
check "AGENTS.md нет" "[ ! -e '$M' ]"
check "в выводе план" "grep -q '\[проверка\]' '$OUT_FILE'"

echo "== 4. все паки; decision пропущен без модели"
fresh_source; new_home
ps_install -Packs all; code=$?
check "exit 0" "[ $code -eq 0 ]"
check "15 агентов" "[ \"\$(count_agents)\" -eq 15 ]"
check "decisionmaker не установлен" "[ ! -e '$A/decisionmaker.md' ]"
check "причина в выводе" "grep -q 'DecisionMaker.*не задан' '$OUT_FILE'"
check "модели account: не проверено" "grep -q 'не проверено' '$OUT_FILE'"
check "маршруты паков в таблице" "grep -q 'BackendDev' '$M' && grep -q 'GameplayCoder' '$M'"

echo "== 5. AGENTS.md без маркеров"
new_home
mkdir -p "$HOME_DIR/.zcode"
printf '# Мои личные инструкции\n' > "$M"
ps_install -Packs gamedev; code=$?
check "exit 2" "[ $code -eq 2 ]"
check "файл не тронут" "grep -q 'Мои личные инструкции' '$M'"
check "агенты не записаны" "[ ! -e '$A' ]"
ps_install -Packs gamedev -Force; code=$?
check "exit 0 с -Force" "[ $code -eq 0 ]"
check "заменён" "grep -q 'agent-core-team:start' '$M'"
check "старая копия в бэкапе" "grep -rq 'Мои личные инструкции' '$HOME_DIR/.zcode/backup'"

echo "== 6. текст вне маркеров сохраняется"
printf '\n# Личное\nВсегда показывай план перед изменениями.\n' >> "$M"
ps_install -Packs web; code=$?
check "exit 0" "[ $code -eq 0 ]"
check "личный текст сохранён" "grep -q 'Всегда показывай план' '$M'"
check "маршруты пересобраны" "grep -q 'FrontendDev' '$M' && ! grep -q 'GameplayCoder' '$M'"
check "один блок" "[ \"\$(grep -c 'agent-core-team:start' '$M')\" -eq 1 ]"

echo "== 7. смена паков убирает лишних, изменённый вручную остаётся"
ps_install -Packs all >/dev/null; code=$?
check "15 агентов" "[ \"\$(count_agents)\" -eq 15 ]"
echo '# локальная правка' >> "$A/mobiledev.md"
ps_install -Packs gamedev; code=$?
check "exit 0" "[ $code -eq 0 ]"
check "11 агентов: ядро + gamedev + оставленный mobiledev" "[ \"\$(count_agents)\" -eq 11 ]"
check "web-агент удалён" "[ ! -e '$A/frontenddev.md' ]"
check "изменённый вручную оставлен" "grep -q 'локальная правка' '$A/mobiledev.md'"
check "замечание в выводе" "grep -q 'изменён вручную' '$OUT_FILE'"
check "ядро на месте" "[ -e '$A/architect.md' ]"

echo "== 8. изменённый установленный агент перезаписывается, старая версия в бэкапе"
echo '# моя правка' >> "$A/architect.md"
b1="$(find "$HOME_DIR/.zcode/backup" -type f | wc -l)"
ps_install -Packs gamedev; code=$?
check "правка снята" "! grep -q 'моя правка' '$A/architect.md'"
check "бэкап правки появился" "[ \"\$(find \"\$HOME_DIR/.zcode/backup\" -type f | wc -l)\" -gt $b1 ]"
check "бэкап содержит правку" "grep -rq 'моя правка' '$HOME_DIR/.zcode/backup'"

echo "== 9. неизвестный пак"
ps_install -Packs nosuch; code=$?
check "exit 1" "[ $code -eq 1 ]"
check "список паков в сообщении" "grep -q 'gamedev' '$OUT_FILE'"

echo "== 10. models.local.json задаёт модель принятия решений"
fresh_source; new_home
cp "$REPO/models.local.example.json" "$SRC/models.local.json"
ps_install -Packs decision -Plan "account:other-plan"; code=$?
check "exit 0" "[ $code -eq 0 ]"
check "decisionmaker установлен" "[ -e '$A/decisionmaker.md' ]"
check "модель из local" "grep -q 'model: \"llamacpp/nemotron-decision-8b\"' '$A/decisionmaker.md'"
check "тариф подставлен" "grep -q 'account:other-plan/GLM-5.4' '$A/architect.md'"
check "маршрут DecisionMaker в таблице" "grep -q 'DecisionMaker' '$M'"
check "локальное правило без Researcher" "grep -q 'нет MiniTask' '$M'"

echo "== 11. проверка доступности локальной модели"
fresh_source; new_home; mkdir -p "$HOME_DIR/.zcode/cli"
printf '{"provider":{"llamacpp":{"kind":"openai-compatible","options":{"baseURL":"http://127.0.0.1:9/v1","apiKey":"k"}}}}' > "$HOME_DIR/.zcode/cli/config.json"
ps_install; code=$?
check "exit 0 (предупреждение, не ошибка)" "[ $code -eq 0 ]"
check "сервер недоступен" "grep -q 'НЕДОСТУПНА: сервер не отвечает' '$OUT_FILE'"
check "предупреждение в итоге" "grep -q 'ВНИМАНИЕ' '$OUT_FILE'"
check "ключ не попал в вывод" "! grep -q '\"k\"' '$OUT_FILE'"
FAKE="$(mktemp -d "${TMPDIR:-/tmp}/act-fake-XXXXXX")"
cat > "$FAKE/server.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        body = json.dumps({"data": [{"id": "qwen3.5-9b"}]}).encode()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
PORT=18937
python -I "$FAKE/server.py" $PORT & FPID=$!
sleep 2
printf '{"provider":{"llamacpp":{"kind":"openai-compatible","options":{"baseURL":"http://127.0.0.1:%s/v1"}}}}' "$PORT" > "$HOME_DIR/.zcode/cli/config.json"
ps_install; code=$?
kill $FPID 2>/dev/null
check "модель доступна" "grep -q 'qwen3.5-9b.*доступна' '$OUT_FILE'"
check "предупреждения нет" "! grep -q 'ВНИМАНИЕ' '$OUT_FILE'"

echo
echo "Пройдено: $PASS, упало: $FAIL"
[ "$FAIL" -eq 0 ]
