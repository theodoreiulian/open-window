"""Generate the Open Window syscall narrow-argument wrappers for Wine's unix syscall tables.

Usage: gen.py <wine-src> <out-dir>   (writes a/ and b/ trees with the two patched files)
"""
import json, re, sys, os, shutil
W, OUT = sys.argv[1], sys.argv[2]
NARROW = r'\b(BOOLEAN|BYTE|UCHAR|CHAR|CCHAR|WCHAR|USHORT|SHORT|WORD|RTL_ATOM|ATOM|LANGID|KPROCESSOR_MODE|UINT8|INT8|bool)\b'

def list64(header):
    s = open(header).read()
    body = s[s.index('#ifdef _WIN64'):s.index('#else', s.index('#ifdef _WIN64'))]
    return re.findall(r'SYSCALL_ENTRY\(\s*0x[0-9a-f]+,\s*(\w+),', body)

def collect(names, srcs):
    out = {}
    for f in srcs:
        s = open(f, errors='replace').read()
        for m in re.finditer(r'\n([A-Za-z_][\w \*]*?)\s+(WINAPI|SYSCALL_API)\s+(N[tT]\w+)\s*\(([^)]*)\)\s*\n?\{', s):
            ret, cc, name, args = m.group(1).strip(), m.group(2), m.group(3), ' '.join(m.group(4).split())
            if name not in names or name in out: continue
            params = [p.strip() for p in args.split(',')] if args.strip() not in ('', 'void') else []
            narrow = [bool(re.search(NARROW, p)) and '*' not in p for p in params]
            if any(narrow): out[name] = (ret, cc, params, narrow)
    return out

def pname(p): return re.findall(r'(\w+)\s*$', p)[0]
def ptype(p): return p[:p.rindex(pname(p))].strip()

def block(funcs, kind):
    lines = ['/* Open Window: PE modules built with clang (llvm-mingw) pass BOOLEAN, BYTE, WORD and',
             ' * WCHAR arguments without extending them, as the Win64 ABI allows; only the low bits',
             ' * of the register or stack slot are defined. The Unix syscall implementations are',
             ' * built with clang for the SysV ABI, which assumes callers extended such arguments to',
             ' * 32 bits, so stale upper bits read as non-zero (restart=TRUE, alertable=TRUE, ...).',
             ' * CrossOver builds its PE side with GCC, which always extends. These wrappers take',
             ' * full-width arguments and narrow them explicitly before calling the implementation. */',
             '',
             'enum ow_syscall_index',
             '{',
             '#define SYSCALL_ENTRY(id,name,args) ow_syscall_index_##name,',
             '    ALL_SYSCALLS',
             '#undef SYSCALL_ENTRY',
             '};',
             '']
    for name, (ret, cc, params, narrow) in sorted(funcs.items()):
        wparams = ', '.join(('ULONG_PTR ' + pname(p)) if n else p for p, n in zip(params, narrow))
        cargs = ', '.join(('(%s)%s' % (ptype(p), pname(p))) if n else pname(p) for p, n in zip(params, narrow))
        lines += ['static %s WINAPI ow_narrow_%s( %s )' % (ret, name, wparams), '{',
                  '    return %s( %s );' % (name, cargs), '}', '']
    cast = '' if kind == 'ntdll' else '(ULONG_PTR)'
    lines += ['#define OW_NARROW_SYSCALL_OVERRIDES \\']
    lines += ['    [ow_syscall_index_%s] = %sow_narrow_%s, \\' % (n, cast, n) for n in sorted(funcs)]
    lines += ['', '']
    return '\n'.join(lines)

def patch_file(rel, funcs, kind, table_decl, entry):
    src = os.path.join(W, rel)
    a = os.path.join(OUT, 'a', rel); b = os.path.join(OUT, 'b', rel)
    os.makedirs(os.path.dirname(a), exist_ok=True); os.makedirs(os.path.dirname(b), exist_ok=True)
    shutil.copy(src, a)
    s = open(src).read()
    old = table_decl + '\n{\n' + entry + '\n    ALL_SYSCALLS\n#undef SYSCALL_ENTRY\n};\n'
    assert s.count(old) == 1, rel
    new = (block(funcs, kind) + '#pragma clang diagnostic push\n'
           '#pragma clang diagnostic ignored "-Winitializer-overrides"\n' + table_decl + '\n{\n' + entry +
           '\n    ALL_SYSCALLS\n#undef SYSCALL_ENTRY\n    OW_NARROW_SYSCALL_OVERRIDES\n};\n#pragma clang diagnostic pop\n')
    open(b, 'w').write(s.replace(old, new))

import glob
nt = collect(set(list64(W + '/dlls/ntdll/ntsyscalls.h')), sorted(glob.glob(W + '/dlls/ntdll/unix/*.c')))
wu = collect(set(list64(W + '/dlls/win32u/win32syscalls.h')), sorted(glob.glob(W + '/dlls/win32u/*.c')))
patch_file('dlls/ntdll/unix/loader.c', nt, 'ntdll', 'static void * const syscalls[] =',
           '#define SYSCALL_ENTRY(id,name,args) name,')
patch_file('dlls/win32u/syscall.c', wu, 'win32u', 'static ULONG_PTR syscalls[] =',
           '#define SYSCALL_ENTRY(id,name,args) (ULONG_PTR)name,')
print('ntdll', len(nt), 'win32u', len(wu))
