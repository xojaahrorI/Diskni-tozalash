#!/usr/bin/env bash
# Linux Disk Analyzer — brauzerda ishlaydigan disk tahlilchisi
# Ishlatish:  ./diskanalyzer.sh [papka=/] [port=8765]
# Qidiruv: dastur/fayl nomini yozing -> paketlar va barcha qoldiqlar chiqadi -> to'liq o'chirish
# Keyin brauzerda oching:  http://127.0.0.1:8765
# To'liq tizimni ko'rish uchun:  sudo ./diskanalyzer.sh /

ROOT="${1:-/}"
PORT="${2:-8765}"

command -v python3 >/dev/null 2>&1 || { echo "python3 kerak: sudo apt install python3"; exit 1; }
command -v du >/dev/null 2>&1 || { echo "du topilmadi"; exit 1; }
[ -d "$ROOT" ] || { echo "Papka topilmadi: $ROOT"; exit 1; }

echo "Disk Analyzer ishga tushdi -> http://127.0.0.1:$PORT  (to'xtatish: Ctrl+C)"
( sleep 1; xdg-open "http://127.0.0.1:$PORT" >/dev/null 2>&1 || true ) &

exec python3 - "$ROOT" "$PORT" <<'PYEOF'
import sys, os, json, shutil, subprocess
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlparse, parse_qs

ROOT = os.path.realpath(sys.argv[1])
PORT = int(sys.argv[2])
PROTECTED = {"/", "/bin", "/boot", "/dev", "/etc", "/home", "/lib", "/lib64", "/opt",
             "/proc", "/root", "/run", "/sbin", "/sys", "/usr", "/var", "/mnt", "/media",
             os.path.realpath(os.path.expanduser("~")), ROOT}

HTML = r"""<!doctype html>
<html lang="uz"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Disk Analyzer</title>
<style>
:root{--bg:#10141c;--card:#182030;--tx:#e6edf7;--mut:#8a97ad;--ac:#4da3ff;--bad:#ff5d5d;--ok:#3ecf8e;--bd:#26324a}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--tx);font:14px system-ui,sans-serif}
header{padding:14px 20px;background:var(--card);border-bottom:1px solid var(--bd);display:flex;gap:12px;align-items:center;flex-wrap:wrap}
h1{font-size:17px;margin:0 8px 0 0}
button,select{background:#22304a;color:var(--tx);border:1px solid var(--bd);border-radius:6px;padding:7px 12px;cursor:pointer;font:inherit}
button:hover{background:#2b3d5e}button.pri{background:var(--ac);color:#06121f;border-color:var(--ac);font-weight:600}
label{color:var(--mut);display:flex;gap:6px;align-items:center}
main{padding:18px 20px;max-width:1200px;margin:auto}
.disk{background:var(--card);border:1px solid var(--bd);border-radius:10px;padding:14px;margin-bottom:14px}
.dbar{height:16px;background:#0c111a;border-radius:8px;overflow:hidden;margin-top:8px}
.dbar>div{height:100%;background:linear-gradient(90deg,var(--ok),var(--ac));}
.crumbs{margin:10px 0;color:var(--mut);word-break:break-all}
.crumbs a{color:var(--ac);cursor:pointer;text-decoration:none}.crumbs a:hover{text-decoration:underline}
table{width:100%;border-collapse:collapse;background:var(--card);border:1px solid var(--bd);border-radius:10px;overflow:hidden}
th,td{padding:8px 12px;text-align:left;border-bottom:1px solid var(--bd)}
th{color:var(--mut);font-weight:500;font-size:12px;text-transform:uppercase}
tr:last-child td{border-bottom:0}tr:hover td{background:#1d2840}
.name{cursor:pointer}.name.dir{color:var(--ac);font-weight:600}
.bar{height:10px;border-radius:5px;background:#0c111a;min-width:120px}
.bar>div{height:100%;border-radius:5px}
.num{text-align:right;white-space:nowrap;font-variant-numeric:tabular-nums}
.del{color:var(--bad);border-color:#5b2a2a;padding:3px 9px}
#status{color:var(--mut);margin-left:auto}.err{color:var(--bad)}
input#q{background:#0c111a;color:var(--tx);border:1px solid var(--bd);border-radius:6px;padding:7px 12px;font:inherit;min-width:230px}
#search .disk{margin-top:12px}.mut{color:var(--mut);font-size:12px}
.pk{display:flex;justify-content:space-between;align-items:center;gap:10px;padding:8px 0;border-bottom:1px solid var(--bd)}
.pk:last-child{border-bottom:0}
</style></head><body>
<header>
  <h1>💽 Disk Analyzer</h1>
  <button class="pri" id="refresh">⟳ Yangilash</button>
  <button id="up">⬆ Yuqoriga</button>
  <input id="q" placeholder="Dastur yoki fayl nomi (masalan: firefox)…">
  <button class="pri" id="sbtn">🔍 Qidirish</button>
  <label><input type="checkbox" id="auto" checked> Avto-yangilash</label>
  <label>har <select id="int"><option>3</option><option selected>5</option><option>10</option><option>30</option></select> soniyada</label>
  <span id="status"></span>
</header>
<main>
  <div class="disk" id="disk"></div>
  <div id="search" style="display:none"></div><div id="browse"><div class="crumbs" id="crumbs"></div>
  <table><thead><tr><th>Nomi</th><th>Ulushi</th><th class="num">Hajmi</th><th class="num">%</th><th></th></tr></thead>
  <tbody id="rows"><tr><td colspan="5">Yuklanmoqda…</td></tr></tbody></table></div>
</main>
<script>
let cur=null, root=null, busy=false, timer=null;
const $=id=>document.getElementById(id);
const esc=s=>s.replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
function fmt(b){const u=['B','KB','MB','GB','TB'];let i=0;while(b>=1024&&i<4){b/=1024;i++}return b.toFixed(i?1:0)+' '+u[i]}
function color(p){return p>40?'#ff5d5d':p>15?'#ffb454':p>5?'#4da3ff':'#3ecf8e'}
async function load(path){
  if(busy)return;busy=true;$('status').textContent='Skanerlanmoqda…';
  try{
    const r=await fetch('/api/ls?path='+encodeURIComponent(path||cur||''));
    const d=await r.json();
    if(d.error){$('status').innerHTML='<span class="err">'+esc(d.error)+'</span>';return}
    cur=d.path;if(!root)root=d.root;render(d);
    $('status').textContent='Yangilandi: '+new Date().toLocaleTimeString()+' ('+d.took+'s)';
  }catch(e){$('status').innerHTML='<span class="err">Server bilan aloqa yo\'q</span>'}
  finally{busy=false}
}
function render(d){
  const pu=d.disk.used/d.disk.total*100;
  $('disk').innerHTML='<b>'+esc(d.disk.mount)+'</b> — '+fmt(d.disk.used)+' band / '+fmt(d.disk.total)+' jami · bo\'sh: '+fmt(d.disk.free)+' ('+pu.toFixed(1)+'%)<div class="dbar"><div style="width:'+pu+'%"></div></div>';
  let parts=d.path.split('/').filter(Boolean),acc='',h='<a data-p="/">/</a>';
  parts.forEach(p=>{acc+='/'+p;h+=' <a data-p="'+esc(acc)+'">'+esc(p)+'</a> /'});
  $('crumbs').innerHTML=h+'  &nbsp;·&nbsp; jami: <b>'+fmt(d.total)+'</b>';
  $('crumbs').querySelectorAll('a').forEach(a=>a.onclick=()=>load(a.dataset.p));
  const tb=$('rows');tb.innerHTML='';
  if(!d.items.length){tb.innerHTML='<tr><td colspan="5">Bo\'sh papka</td></tr>';return}
  d.items.forEach(it=>{
    const p=d.total?it.size/d.total*100:0,tr=document.createElement('tr');
    tr.innerHTML='<td class="name '+(it.dir?'dir':'')+'">'+(it.dir?'📁 ':it.link?'🔗 ':'📄 ')+esc(it.name)+'</td>'+
      '<td><div class="bar"><div style="width:'+Math.max(p,0.5)+'%;background:'+color(p)+'"></div></div></td>'+
      '<td class="num">'+fmt(it.size)+'</td><td class="num">'+p.toFixed(1)+'%</td>'+
      '<td class="num"><button class="del">🗑 O\'chirish</button></td>';
    if(it.dir)tr.querySelector('.name').onclick=()=>load(it.path);
    tr.querySelector('.del').onclick=()=>del(it);
    tb.appendChild(tr);
  });
}
async function del(it){
  if(!confirm('DIQQAT! Butunlay o\'chiriladi (qaytarib bo\'lmaydi):\n\n'+it.path+'\n'+fmt(it.size)))return;
  const r=await fetch('/api/delete',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({path:it.path})});
  const d=await r.json();if(d.error)alert('Xato: '+d.error);load(cur);
}
function schedule(){clearInterval(timer);if($('auto').checked)timer=setInterval(()=>{if(!searching)load(cur)},$('int').value*1000)}
let searching=false,SD=null;
const LEFT=['/.config/','/.cache/','/.local/share/','/.mozilla/','/.var/app/','/opt/','/var/lib/','/var/cache/','/var/log/','/etc/'];
const isLeft=p=>LEFT.some(x=>p.includes(x));
async function post(url,body){const r=await fetch(url,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});return r.json()}
function showSearch(h){const s=$('search');s.style.display='block';s.innerHTML=h;$('browse').style.display='none';$('disk').style.display='none'}
function backBrowse(){searching=false;$('search').style.display='none';$('browse').style.display='';$('disk').style.display='';load(cur)}
async function search(){
  const q=$('q').value.trim();
  if(q.length<2){alert('Kamida 2 ta belgi kiriting');return}
  searching=true;
  showSearch('<div class="disk">«'+esc(q)+'» qidirilmoqda… butun diskni skanerlash bir necha daqiqa olishi mumkin.</div>');
  try{
    const d=await (await fetch('/api/search?q='+encodeURIComponent(q))).json();
    if(d.error){showSearch('<button id="back">← Orqaga</button><div class="disk err">'+esc(d.error)+'</div>');$('back').onclick=backBrowse;return}
    SD=d;renderSearch(d);
  }catch(e){showSearch('<button id="back">← Orqaga</button><div class="disk err">Server javob bermadi</div>');$('back').onclick=backBrowse}
}
const chosen=()=>[...document.querySelectorAll('.ck:checked')].map(c=>SD.files[+c.dataset.i]);
function updInfo(){const c=chosen();$('selinfo').textContent='Tanlangan: '+c.length+' ta, '+fmt(c.reduce((a,f)=>a+f.size,0))}
function renderSearch(d){
  let h='<button id="back">← Papkalarga qaytish</button> <b style="margin-left:10px">«'+esc(d.q)+'» bo\'yicha natija</b>';
  h+='<div class="disk"><b>📦 O\'rnatilgan dasturlar ('+d.packages.length+')</b>';
  if(!d.packages.length)h+='<div class="mut">Paket menejerida topilmadi (qo\'lda o\'rnatilgan bo\'lishi mumkin) — pastdagi fayllarni o\'chiring.</div>';
  d.packages.forEach((p,i)=>{h+='<div class="pk"><span><b>'+esc(p.name)+'</b> <span class="mut">'+esc(p.version)+' · '+esc(p.manager)+(p.residual?' · faqat qoldiq sozlamalar':'')+'</span></span><button class="del" data-i="'+i+'">💣 To\'liq o\'chirish</button></div>'});
  h+='<div class="mut" style="margin-top:8px">«To\'liq o\'chirish» dasturni (sozlamalari bilan) o\'chiradi, keyin pastda tanlangan qoldiq fayllarni ham o\'chiradi.</div></div>';
  h+='<div class="disk"><b>📂 Topilgan fayl va papkalar ('+d.files.length+', jami '+fmt(d.total)+')</b>'+(d.truncated?' <span class="mut">(ro\'yxat qisqartirilgan)</span>':'');
  h+='<div style="margin:10px 0;display:flex;gap:8px;flex-wrap:wrap;align-items:center"><button id="selall">Hammasini tanlash</button><button id="selnone">Tanlovni bekor qilish</button><button id="delsel" class="del">🗑 Faqat tanlanganlarni o\'chirish</button><span id="selinfo" class="mut"></span></div>';
  h+='<div class="mut">Diqqat: nom bo\'yicha qidiruv begona fayllarni ham topishi mumkin — o\'chirishdan oldin ro\'yxatni tekshiring. Avtomatik belgilanganlari: sozlama, kesh va qoldiq papkalar.</div><table><tbody>';
  d.files.forEach((f,i)=>{h+='<tr><td style="width:30px"><input type="checkbox" class="ck" data-i="'+i+'" '+(isLeft(f.path)?'checked':'')+'></td><td>'+(f.dir?'📁 ':'📄 ')+esc(f.path)+'</td><td class="num">'+fmt(f.size)+'</td></tr>'});
  h+='</tbody></table></div>';
  showSearch(h);
  $('back').onclick=backBrowse;
  $('selall').onclick=()=>{document.querySelectorAll('.ck').forEach(c=>c.checked=true);updInfo()};
  $('selnone').onclick=()=>{document.querySelectorAll('.ck').forEach(c=>c.checked=false);updInfo()};
  document.querySelectorAll('.ck').forEach(c=>c.onchange=updInfo);
  $('delsel').onclick=onlyFiles;
  document.querySelectorAll('.pk button').forEach(b=>b.onclick=()=>fullRemove(SD.packages[+b.dataset.i]));
  updInfo();
}
function report(d){let m='Fayllardan o\'chirildi: '+d.deleted+' ta';if(d.failed&&d.failed.length)m+='\n\nO\'chirilmadi ('+d.failed.length+'):\n'+d.failed.slice(0,15).map(f=>f.path+' — '+f.error).join('\n');return m}
const removeFiles=list=>list.length?post('/api/delete_many',{paths:list.map(f=>f.path)}):Promise.resolve({deleted:0,failed:[]});
async function onlyFiles(){
  const c=chosen();if(!c.length){alert('Hech narsa tanlanmagan');return}
  if(!confirm(c.length+' ta element ('+fmt(c.reduce((a,f)=>a+f.size,0))+') butunlay o\'chiriladi. Qaytarib bo\'lmaydi. Davom etasizmi?'))return;
  const d=await removeFiles(c);alert(report(d));search();
}
async function fullRemove(p){
  const c=chosen();
  if(!confirm('"'+p.name+'" ('+p.manager+') dasturi o\'chiriladi, so\'ng tanlangan '+c.length+' ta qoldiq fayl/papka ham o\'chiriladi.\nQaytarib bo\'lmaydi. Davom etasizmi?'))return;
  showSearch('<div class="disk">O\'chirilmoqda… bir necha daqiqa olishi mumkin, sahifani yopmang.</div>');
  const u=await post('/api/uninstall',{manager:p.manager,name:p.name});
  if(u.error){alert('Dasturni o\'chirishda xato:\n'+u.error+(u.log?'\n\n'+u.log:''));search();return}
  const d=await removeFiles(c);alert('Dastur o\'chirildi.\n'+report(d));search();
}
$('sbtn').onclick=search;$('q').onkeydown=e=>{if(e.key==='Enter')search()};
$('refresh').onclick=()=>{if(searching)search();else load(cur)};
$('up').onclick=()=>{if(cur&&cur!=='/')load(cur.replace(/\/[^\/]+\/?$/,'')||'/')};
$('auto').onchange=schedule;$('int').onchange=schedule;
load('');schedule();
</script></body></html>"""

def scan(path):
    import time
    t0 = time.time()
    path = os.path.realpath(path)
    if not os.path.isdir(path):
        return {"error": "Papka mavjud emas: " + path}
    sizes = {}
    try:
        out = subprocess.run(["du", "-x", "-B1", "-d1", path], capture_output=True,
                             text=True, timeout=180).stdout
        for line in out.splitlines():
            s, _, p = line.partition("\t")
            if s.isdigit():
                sizes[p] = int(s)
    except subprocess.TimeoutExpired:
        pass
    items, total = [], 0
    try:
        entries = list(os.scandir(path))
    except PermissionError:
        return {"error": "Ruxsat yo'q (sudo bilan ishga tushiring): " + path}
    for e in entries:
        try:
            st = e.stat(follow_symlinks=False)
            isdir = e.is_dir(follow_symlinks=False)
            link = e.is_symlink()
        except OSError:
            continue
        size = sizes.get(e.path, 0) if isdir else st.st_blocks * 512
        total += size
        items.append({"name": e.name, "path": e.path, "size": size, "dir": isdir, "link": link})
    items.sort(key=lambda x: -x["size"])
    try:
        total = max(total, sizes.get(path, total))
    except Exception:
        pass
    u = shutil.disk_usage(path)
    mount = path
    while not os.path.ismount(mount) and mount != "/":
        mount = os.path.dirname(mount)
    return {"path": path, "root": ROOT, "total": total, "items": items[:500],
            "disk": {"total": u.total, "used": u.used, "free": u.free, "mount": mount},
            "took": round(time.time() - t0, 2)}

import re, time
PKG_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._+:@-]*$')
EXCL = ["/proc", "/sys", "/dev", "/run", "/mnt", "/media"]
NO_DELETE_PREFIX = ("/proc", "/sys", "/dev", "/boot", "/run")

def have(x): return shutil.which(x) is not None

def run(cmd, timeout=60, env=None):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)
        return r.returncode, (r.stdout or "") + (r.stderr or "")
    except Exception as ex:
        return 1, str(ex)

def find_packages(q):
    ql, res = q.lower(), []
    if have("dpkg-query"):
        rc, out = run(["dpkg-query", "-W", "-f=${Package}\t${Version}\t${db:Status-Abbrev}\n"])
        for l in out.splitlines():
            p = l.split("\t")
            if len(p) == 3 and ql in p[0].lower():
                st = p[2].strip()
                if st.startswith("ii"):
                    res.append({"manager": "apt", "name": p[0], "version": p[1], "residual": False})
                elif st.startswith("rc"):
                    res.append({"manager": "apt", "name": p[0], "version": p[1], "residual": True})
    if have("rpm") and not have("dpkg-query"):
        rc, out = run(["rpm", "-qa", "--qf", "%{NAME}\t%{VERSION}-%{RELEASE}\n"])
        for l in out.splitlines():
            p = l.split("\t")
            if len(p) == 2 and ql in p[0].lower():
                res.append({"manager": "rpm", "name": p[0], "version": p[1], "residual": False})
    if have("pacman"):
        rc, out = run(["pacman", "-Q"])
        for l in out.splitlines():
            p = l.split()
            if len(p) >= 2 and ql in p[0].lower():
                res.append({"manager": "pacman", "name": p[0], "version": p[1], "residual": False})
    if have("snap"):
        rc, out = run(["snap", "list"])
        for l in out.splitlines()[1:]:
            p = l.split()
            if len(p) >= 2 and ql in p[0].lower():
                res.append({"manager": "snap", "name": p[0], "version": p[1], "residual": False})
    if have("flatpak"):
        rc, out = run(["flatpak", "list", "--app", "--columns=application,name,version"])
        for l in out.splitlines():
            p = l.split("\t")
            if p and ql in l.lower() and PKG_RE.match(p[0].strip()):
                res.append({"manager": "flatpak", "name": p[0].strip(),
                            "version": (p[2].strip() if len(p) > 2 else ""), "residual": False})
    return res[:60]

def esc_glob(s):
    return re.sub(r'([\\*?\[\]])', r'\\\1', s)

def find_files(q):
    cmd = ["find", "/", "("]
    for i, e in enumerate(EXCL):
        if i: cmd.append("-o")
        cmd += ["-path", e]
    cmd += [")", "-prune", "-o", "-iname", "*" + esc_glob(q) + "*", "-print"]
    pr = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    try:
        out, _ = pr.communicate(timeout=150)
    except subprocess.TimeoutExpired:
        pr.kill()
        out, _ = pr.communicate()
    kept, keptset = [], set()
    for p in sorted(set(l for l in out.splitlines() if l.startswith("/"))):
        a, skip = os.path.dirname(p), False
        while a and a != "/":
            if a in keptset:
                skip = True
                break
            a = os.path.dirname(a)
        if not skip:
            kept.append(p)
            keptset.add(p)
    truncated = len(kept) > 400
    kept = kept[:400]
    sizes = {}
    for i in range(0, len(kept), 100):
        rc, o = run(["du", "-s", "-B1", "--"] + kept[i:i + 100], timeout=120)
        for l in o.splitlines():
            s, _, p = l.partition("\t")
            if s.isdigit(): sizes[p] = int(s)
    files = [{"path": p, "size": sizes.get(p, 0), "dir": os.path.isdir(p) and not os.path.islink(p)} for p in kept]
    files.sort(key=lambda x: -x["size"])
    return files, truncated

def owned_by_pkg(p):
    if p.startswith(("/home/", "/root/", "/tmp/")): return False
    if have("dpkg-query"): return run(["dpkg-query", "-S", "--", p], 20)[0] == 0
    if have("rpm"): return run(["rpm", "-qf", "--", p], 20)[0] == 0
    if have("pacman"): return run(["pacman", "-Qo", "--", p], 20)[0] == 0
    return False

def safe_delete(p):
    if not isinstance(p, str) or not p.startswith("/"):
        return "Noto'g'ri yo'l"
    p = os.path.normpath(p)
    parent = os.path.realpath(os.path.dirname(p))
    target = os.path.join(parent, os.path.basename(p))
    if target in PROTECTED or parent in ("/", "/home") or target.startswith(NO_DELETE_PREFIX):
        return "Himoyalangan tizim yo'li"
    if not os.path.lexists(target):
        return None
    if owned_by_pkg(target):
        return "Dastur paketiga tegishli — avval dasturni o'chiring"
    try:
        if os.path.islink(target) or os.path.isfile(target):
            os.unlink(target)
        else:
            shutil.rmtree(target)
    except Exception as ex:
        return str(ex)
    return None

def uninstall(manager, name):
    if not isinstance(name, str) or not PKG_RE.match(name):
        return {"error": "Noto'g'ri paket nomi"}
    if os.geteuid() != 0 and manager != "flatpak":
        return {"error": "Root huquqi kerak. Dasturni shunday qayta ishga tushiring: sudo ./diskanalyzer.sh"}
    env = dict(os.environ, DEBIAN_FRONTEND="noninteractive")
    if manager == "apt":
        steps = [["apt-get", "purge", "-y", name], ["apt-get", "autoremove", "--purge", "-y"]]
    elif manager == "rpm":
        pm = "dnf" if have("dnf") else "yum"
        steps = [[pm, "remove", "-y", name]]
    elif manager == "pacman":
        steps = [["pacman", "-Rns", "--noconfirm", name]]
    elif manager == "snap":
        steps = [["snap", "remove", "--purge", name]]
    elif manager == "flatpak":
        steps = [["flatpak", "uninstall", "-y", "--delete-data", name]]
    else:
        return {"error": "Noma'lum paket menejeri"}
    log = ""
    for st in steps:
        rc, out = run(st, 900, env)
        log += out[-800:]
        if rc != 0:
            return {"error": "Buyruq muvaffaqiyatsiz: " + " ".join(st), "log": log[-1500:]}
    return {"ok": True, "log": log[-1500:]}

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body, ctype="application/json"):
        b = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype + "; charset=utf-8")
        self.send_header("Content-Length", str(len(b)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b)
    def do_GET(self):
        u = urlparse(self.path)
        if u.path == "/":
            return self.send(200, HTML, "text/html")
        if u.path == "/api/search":
            q = parse_qs(u.query).get("q", [""])[0].strip()
            if len(q) < 2 or len(q) > 100:
                return self.send(200, json.dumps({"error": "Qidiruv so'zi 2-100 belgi bo'lsin"}))
            files, trunc = find_files(q)
            return self.send(200, json.dumps({"q": q, "packages": find_packages(q), "files": files,
                                              "total": sum(f["size"] for f in files), "truncated": trunc}))
        if u.path == "/api/ls":
            p = parse_qs(u.query).get("path", [""])[0] or ROOT
            return self.send(200, json.dumps(scan(p)))
        self.send(404, "{}")
    def do_POST(self):
        try:
            n = int(self.headers.get("Content-Length", 0))
            data = json.loads(self.rfile.read(n) or b"{}")
        except Exception:
            return self.send(200, json.dumps({"error": "Noto'g'ri so'rov"}))
        if self.path == "/api/delete":
            err = safe_delete(data.get("path"))
            return self.send(200, json.dumps({"error": err} if err else {"ok": True}))
        if self.path == "/api/delete_many":
            deleted, failed = 0, []
            for p in (data.get("paths") or [])[:1000]:
                err = safe_delete(p)
                if err: failed.append({"path": p, "error": err})
                else: deleted += 1
            return self.send(200, json.dumps({"deleted": deleted, "failed": failed}))
        if self.path == "/api/uninstall":
            return self.send(200, json.dumps(uninstall(data.get("manager"), data.get("name"))))
        self.send(404, "{}")

ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
PYEOF
