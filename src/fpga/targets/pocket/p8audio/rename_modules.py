# Prefixes every module defined in a SpinalHDL netlist so a second
# VexiiRiscv can sit in the same Quartus project as the main CPU.
import re, sys
src, dst, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(src).read()
names = re.findall(r'^module\s+(\w+)', text, re.M)
pattern = re.compile(r'\b(' + '|'.join(map(re.escape, sorted(names, key=len, reverse=True))) + r')\b')
def fix(line):
    m = re.match(r'^(\s*)(module\s+)?(\w+)(\s+\w+\s*\(|\s*\(|\s*#|\s*$)', line)
    return line
out = []
for line in text.splitlines(keepends=True):
    s = line.lstrip()
    if s.startswith('module '):
        line = re.sub(r'^(\s*module\s+)(\w+)', lambda m: m.group(1) + prefix + m.group(2), line)
    else:
        # instantiation: "  Name instName (" or "  Name #("
        line = re.sub(r'^(\s*)(\w+)(\s+(#|\w+\s*\())', lambda m: m.group(1) + (prefix + m.group(2) if m.group(2) in names else m.group(2)) + m.group(3), line)
    out.append(line)
open(dst, 'w').write(''.join(out))
print(len(names), 'modules prefixed')
