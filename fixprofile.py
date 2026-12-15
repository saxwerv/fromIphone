import io, re
src = io.open(r"D:\iosPhoto\build-profile.json5", encoding="utf-8").read()
dst = io.open(r"D:\BLELive\build-profile.json5", encoding="utf-8").read()
i = src.index('"signingConfigs"')
j = src.index('"products"')
block = src[i:j].rstrip().rstrip(',')
# replace the signingConfigs section in dst
di = dst.index('"signingConfigs"')
dj = dst.index('"products"')
new = dst[:di] + block + ',\n    ' + dst[dj:]
io.open(r"D:\BLELive\build-profile.json5", "w", encoding="utf-8").write(new)
print("ok", len(block))
