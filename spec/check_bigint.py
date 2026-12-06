import sys, math
from sympy import factorint, isprime
def iroot(n,k):
    lo,hi=0,1
    while hi**k<=n: hi*=2
    while lo<hi-1:
        m=(lo+hi)//2
        if m**k<=n: lo=m
        else: hi=m
    return lo
bad=0; n=0
for line in sys.stdin:
    p=line.split()
    n+=1
    if p[0]=="F":
        v=int(p[1]); pr=p[2]=="true"
        fac={int(a):int(b) for a,b in (x.split("^") for x in p[3].split("*"))}
        if fac!=factorint(v) or pr!=isprime(v): bad+=1; print("BAD",line)
        continue
    a,b=int(p[0]),int(p[1])
    exp=[a+b,a-b,a*b,(a>b)-(a<b)]
    if b!=0:
        q=a//b; r=a-q*b
        tq=abs(a)//abs(b)*(1 if (a>=0)==(b>0) else -1); tr=a-tq*b
        exp+= [q,r,tq,tr]
    got=[int(x) for x in p[2:6]]
    if b!=0: got+=[int(x) for x in p[6:10]]
    exp.append(math.gcd(a,b)); got.append(int(p[10]))
    exp.append(iroot(abs(a),2)); got.append(int(p[11]))
    exp.append(iroot(abs(a),3)); got.append(int(p[12]))
    if exp!=got: bad+=1; print("BAD",line.strip(),exp,got)
print("lines",n,"bad",bad)
