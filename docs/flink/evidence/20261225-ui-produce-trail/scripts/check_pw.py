import sys, subprocess, bcrypt
h = subprocess.check_output(["docker","exec","cmt-pg18","psql","-U","postgres","-d","traffic","-tAc","select password from carmonit.sys_user where user_name='admin'"]).decode().strip()
print("hash:", h)
for p in ["Admin@123","Admin@12345","admin123","Admin123!","Admin@1234","admin@123","RuoYi@123","123456","Admin#123","Admin@2024","Admin@2025","Admin@2026"]:
    try:
        if bcrypt.checkpw(p.encode(), h.encode()):
            print("MATCH", p)
    except Exception as e:
        print("err", p, e)
