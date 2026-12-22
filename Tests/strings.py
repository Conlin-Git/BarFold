#!/usr/bin/env python3
"""核对界面文案：每条中文原文都要有英文翻译，译文没有多余条目。"""
import plistlib
import re
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parent.parent
han = re.compile(r'[\u4e00-\u9fff]')
spec = re.compile(r'%(?:\d+\$)?(?:lld|u|d|@)')
# 拼音读音对照和仅作菜单原文的键，不在界面中显示。
ignored = {'音乐', '音月', '银行', '银航', '长', '常', '有新版本 '}


def literals(text):
    """返回字符串字面量，插值写作 %，并展开插值内的字面量。"""
    found = []

    def read(i):
        i += 1
        value = ''
        while text[i] != '"':
            if text[i] != '\\':
                value += text[i]
                i += 1
            elif text[i + 1] == '(':
                depth, i = 1, i + 2
                while depth:
                    if text[i] == '"':
                        i = read(i)
                        continue
                    depth += (text[i] == '(') - (text[i] == ')')
                    i += 1
                value += '%'
            else:
                value += {'n': '\n', 't': '\t'}.get(text[i + 1], text[i + 1])
                i += 2
        found.append(value)
        return i + 1

    i = 0
    while i < len(text):
        if text.startswith('//', i):
            end = text.find('\n', i)
            i = len(text) if end < 0 else end
        elif text[i] == '"':
            i = read(i)
        else:
            i += 1
    return found


xml = subprocess.run(
    ['plutil', '-convert', 'xml1', '-o', '-', str(root / 'Resources/en.lproj/Localizable.strings')],
    check=True, capture_output=True).stdout
table = plistlib.loads(xml)
# 格式化文案中的 %% 是普通百分号。
keys = {spec.sub('%', key.replace('%%', '\0')).replace('\0', '%'): key for key in table}
used = set()
missing = set()
for path in sorted((root / 'Sources').glob('*.swift')):
    for value in literals(path.read_text()):
        if value in keys:
            used.add(value)
        elif han.search(value) and value not in ignored:
            missing.add(f'{path.name}：{value}')
# 系统控件的字面量会自动翻译，其余位置必须经过 L 或 localized。
wrapped = re.compile(
    r'(?:\bL|localized|Text|Button|Toggle|Label|Picker|TextField|Menu|DisclosureGroup|Slider'
    r'|ContentUnavailableView|instruction|help|accessibilityLabel|SettingsRadios)\(')
# 菜单标题、设置页标题和说明在各自的函数内翻译，枚举原文通过 title 翻译。
inside = re.compile(r'\s*(?:case \w+ = |add\(|caption\(|hint\(|private static let readings)')
plain = []
for path in sorted((root / 'Sources').glob('*.swift')):
    lines = path.read_text().splitlines()
    for number, line in enumerate(lines):
        code = re.sub(r'//.*', '', line)
        if not han.search(code) or inside.match(code) or 'withTitle: "菜单栏管理"' in code:
            continue
        # 参数可能写在调用的下一行。
        context = ' '.join(part.strip() for part in lines[max(0, number - 2):number])
        first = re.search(r'"[^"]*[\u4e00-\u9fff]', code)
        if not wrapped.search(code[:first.start()]) and not (
                code.lstrip()[0] in '"?:' or 'screen ?' in code or 'autoRehide ?' in code
                or 'always ?' in code) or (
                code.lstrip()[0] in '"?:' and not wrapped.search(context + code[:first.start()])
                and 'hint(' not in context):
            plain.append(f'{path.name}:{number + 1}')
problems = [f'未接入翻译 {item}' for item in plain]
problems += [f'缺少英文翻译 {item}' for item in sorted(missing)]
problems += [f'未使用的翻译 {keys[key]}' for key in sorted(set(keys) - used)]
problems += [
    f'占位符不一致 {key}' for key, value in table.items()
    if sorted(re.sub(r'\d+\$', '', s) for s in spec.findall(key))
    != sorted(re.sub(r'\d+\$', '', s) for s in spec.findall(value)) or not value.strip()]
if problems:
    sys.exit('\n'.join(problems))
print(f'PASS · {len(table)} 条界面文案均有英文翻译，占位符一致')
