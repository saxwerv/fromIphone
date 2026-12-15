import io
p = r"D:\BLELive\build-profile.json5"
s = io.open(p, encoding="utf-8").read()
i = s.index('"signingConfigs"')
j = s.index('"products"')
s = s[:i] + '"signingConfigs": [],\n    ' + s[j:]
io.open(p, "w", encoding="utf-8").write(s)
print(s[:260])
