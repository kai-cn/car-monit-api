import os, re, json

def strip_comments(src):
    out=[]; i=0; n=len(src); state='code'
    while i<n:
        c=src[i]; nxt=src[i+1] if i+1<n else ''
        if state=='code':
            if c=='/' and nxt=='/': state='line'; i+=2; continue
            if c=='/' and nxt=='*': state='block'; i+=2; continue
            if c=='"': state='str'; out.append(c); i+=1; continue
            if c=="'": state='char'; out.append(c); i+=1; continue
            out.append(c); i+=1
        elif state=='line':
            if c=='\n': state='code'; out.append(c)
            i+=1
        elif state=='block':
            if c=='*' and nxt=='/': state='code'; i+=2; continue
            if c=='\n': out.append('\n')
            i+=1
        elif state=='str':
            out.append(c)
            if c=='\\' and i+1<n: out.append(src[i+1]); i+=2; continue
            if c=='"': state='code'
            i+=1
        elif state=='char':
            out.append(c)
            if c=='\\' and i+1<n: out.append(src[i+1]); i+=2; continue
            if c=="'": state='code'
            i+=1
    return ''.join(out)

root = "/workspace"
results = []
for dirpath, dirs, files in os.walk(root):
    if ".git" in dirpath or "/audit" in dirpath:
        continue
    for f in files:
        if not f.endswith("Controller.java"):
            continue
        p = os.path.join(dirpath, f)
        src = strip_comments(open(p, encoding="utf-8", errors="ignore").read())
        cls_idx = src.find("public class")
        if cls_idx < 0: cls_idx = 0
        cls_api = re.search(r'@Api\(([^)]*)\)', src[:cls_idx], re.S)
        cls_tags = ""
        if cls_api:
            m = re.search(r'tags\s*=\s*"([^"]*)"', cls_api.group(1))
            cls_tags = m.group(1) if m else cls_api.group(1).strip()
        base = ""
        for cm in re.finditer(r'@RequestMapping\(\s*(?:value\s*=\s*|path\s*=\s*)?\{?"([^"]*)"', src[:cls_idx]):
            base = cm.group(1)
        for mm in re.finditer(r'@(Get|Post|Put|Delete|Patch|Request)Mapping\s*(\([^)]*\))?', src[cls_idx:], re.S):
            ann = mm.group(0)
            method = mm.group(1).replace("Mapping","").upper() if mm.group(1)!="Request" else None
            if mm.group(1)=="Request":
                m2 = re.search(r'method\s*=\s*\{?\s*RequestMethod\.(\w+)', ann)
                method = m2.group(1) if m2 else "ANY"
            pathm = re.search(r'(?:value\s*=\s*|path\s*=\s*)\{?"([^"]*)"', ann)
            if not pathm: pathm = re.search(r'\(\s*"([^"]*)"', ann)
            path = pathm.group(1) if pathm else ""
            after = src[cls_idx+mm.end(): cls_idx+mm.end()+1500]
            pm = re.search(r'public\s+([\w<>,\[\]\.\s\?]+?)\s+(\w+)\s*\(', after)
            if not pm: continue
            if re.search(r'@(?:Get|Post|Put|Delete|Patch|Request)Mapping', after[:pm.start()]): continue
            ret, name = pm.group(1), pm.group(2)
            lo = max(0, cls_idx+mm.start()-700); hi = min(len(src), cls_idx+mm.start()+700)
            apis = list(re.finditer(r'@ApiOperation\s*\(([^)]*)\)', src[lo:hi], re.S))
            apiop = ""
            if apis:
                apis.sort(key=lambda a: abs((lo+a.start()) - (cls_idx+mm.start())))
                a = apis[0].group(1)
                am = re.search(r'value\s*=\s*"([^"]*)"', a) or re.search(r'"([^"]*)"', a)
                apiop = am.group(1) if am else a.strip()
            start = cls_idx+mm.end()+pm.end()-1
            depth=0; i=start
            while i < len(src):
                if src[i]=='(': depth+=1
                elif src[i]==')':
                    depth-=1
                    if depth==0: break
                i+=1
            params = re.sub(r'\s+',' ',src[start+1:i]).strip()
            results.append({"file":p.replace(root+"/",""),"class":f[:-5],"tag":cls_tags,"base":base,
                            "method":method,"path":path,"api":apiop,"name":name,
                            "ret":re.sub(r'\s+',' ',ret).strip(),"params":params[:400]})
seen=set(); out=[]
for r in results:
    k=(r["file"],r["name"],r["path"])
    if k in seen: continue
    seen.add(k); out.append(r)
out.sort(key=lambda r:(r["file"],r["path"],r["name"]))
json.dump(out, open("/workspace/audit/evidence/portal/endpoints.json","w",encoding="utf-8"), ensure_ascii=False, indent=1)
print(len(out),"endpoints")
