#!/bin/bash
# Snapshot a verified marked pair without running Word, changing preferences, or printing.
set -euo pipefail
if [[ $# != 1 || -e "$1" ]]; then echo "Usage: Tests/word-manual-kit.sh <new-directory>" >&2; exit 2; fi
case $1 in /*) dest=$1 ;; *) dest="$PWD/$1" ;; esac
cd "$(dirname "$0")/.."
./build/word-check --check-libre-reference
umask 077
mkdir -- "$dest"
reference=LibreOffice
[[ ! -f build/word-test/LibreOffice-reference-layout.json ]] || reference=LibreOffice-reference
for name in layout.docx review.docx modern-plain.docx fixture-id.txt "$reference-layout.pdf" "$reference-review.pdf" "$reference-layout.json"; do
  cp -- "build/word-test/$name" "$dest/$name"
done
cp -- build/word-check "$dest/word-check"
cat > "$dest/verify.command" <<'RUN'
#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./word-check --fixture-dir "$PWD" --check-libre-reference
exec ./word-check --fixture-dir "$PWD" --manual-word-pdf "$PWD/layout.pdf" "$PWD/review.pdf"
RUN
chmod 700 "$dest/verify.command"
cat > "$dest/说明.txt" <<'TEXT'
本目录是同一批的两份合成 DOCX 及 LibreOffice 实际 PDF 参考。请勿修改源文件。
在 Microsoft Word 依次打开 layout.docx 和 review.docx，选择「文件 → 另存为 → PDF → 最适合打印」，在本机本目录保存为 layout.pdf 和 review.pdf。
modern-plain.docx 是仅供排查的单段现代 DOCX 控制，并非必做的第三份。
不要覆盖 LibreOffice 的两个参考 PDF，不用打印，不要选择联网转换，不需要给 Word 整个项目目录权限。
完成后双击 verify.command。它不启动 Word，只验证 PDF 文件、可见批号、字体、公式、跨页表格和审阅标记；结果保存在 manual-word-report 下。
这里的通过仅说明手工 Word 导出与 LibreOffice 的版面已对照；不证明 TankPrint 能自动导出。缺少可识别的 Word PDF 创建器信息时，工具会说明无法确认来源。
TEXT
"$dest/word-check" --fixture-dir "$dest" --check-libre-reference
printf 'Manual Word comparison kit: %s\n' "$dest"
