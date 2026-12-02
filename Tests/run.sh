#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p build/cache
swiftc -O -D FOLDZIP_TEST -module-cache-path build/cache -import-objc-header Sources/ArchiveBridge.h Sources/Archive.swift Sources/SevenZip.swift Tests/RoundTrip.swift -larchive -o build/roundtrip
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
python3 - "$fixture" <<'PY'
import os,pathlib,sys,zipfile
p=pathlib.Path(sys.argv[1])
(p/'项目/子目录').mkdir(parents=True)
(p/'项目/空目录').mkdir()
(p/'项目/零字节').touch()
(p/'备注.txt').write_text("归档检查 é 😀\n")
(p/'项目/.hidden').write_bytes(b'hidden')
(p/'外部依赖').mkdir()
(p/'外部依赖/private.txt').write_text('external contents must stay out')
(p/'项目/node_modules').symlink_to(p/'外部依赖', target_is_directory=True)
(p/'项目/空目录/broken').symlink_to('missing')
(p/'项目/子目录/循环').symlink_to('..', target_is_directory=True)
os.mkfifo(p/'项目/子目录/pipe')
(p/'项目/普通工程/node_modules').mkdir(parents=True)
(p/'项目/普通工程/node_modules/package.json').write_text('{}')
(p/'项目/子目录/样本.bin').write_bytes(os.urandom(32*1024*1024))
(p/'corrupt.zip').write_bytes(b'broken')
with zipfile.ZipFile(p/'damaged-data.zip','w') as z: z.writestr('sample',b'payload')
f=p/'damaged-data.zip'; f.write_bytes(f.read_bytes().replace(b'payload',b'damaged'))
with zipfile.ZipFile(p/'empty.zip','w'): pass
PY
(cd "$fixture" && /usr/bin/bsdtar -cf external.zip --format zip --options zip:encryption=aes256 --passphrase fixture-key 备注.txt)
build/roundtrip "$fixture"
Resources/7zip/7zz t -t7z "$fixture/plain.7z" >/dev/null
Resources/7zip/7zz t -t7z "$fixture/locked.7z" <<< '临时测试 🔐' >/dev/null
Resources/7zip/7zz l -slt "$fixture/locked.7z" > "$fixture/methods"
rg -q '7zAES' "$fixture/methods"
echo '7-Zip 格式、AES 方法与数据校验通过' 
/usr/bin/unzip -tqq "$fixture/plain.zip"
/usr/bin/bsdtar --passphrase '临时测试 🔐' -xOf "$fixture/locked.zip" 项目/子目录/样本.bin | cmp - "$fixture/项目/子目录/样本.bin"
python3 - "$fixture/locked.zip" <<'PY'
import sys,zipfile,struct
with zipfile.ZipFile(sys.argv[1]) as z:
 for i in (e for e in z.infolist() if e.file_size > 0):
  extra=i.extra; aes=False
  while extra:
   tag,n=struct.unpack_from('<HH',extra); data=extra[4:4+n]; extra=extra[4+n:]
   if tag==0x9901: aes=data[2:4]==b'AE' and data[4]==3
  assert i.flag_bits & 1 and i.compress_type==99 and aes, i.filename
print('独立读取 ZIP、AES-256 格式标记通过')
PY
