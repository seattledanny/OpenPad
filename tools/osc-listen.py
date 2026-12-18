#!/usr/bin/env python3
# Record OSC (e.g. djay Pro output) to a .tsv for tools/djay-replay.py and the openpad-test djay/phrase checks.
# Usage: python3 tools/osc-listen.py PORT OUT.tsv   (rows: unix time TAB address TAB type tag TAB JSON args)
import socket, struct, sys, time, json
port=int(sys.argv[1]); out=open(sys.argv[2],"a",buffering=1)
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.bind(("127.0.0.1",port))
def rs(b,i):
    j=b.index(b"\0",i); v=b[i:j].decode("latin-1"); return v,(j+4)&~3
def parse(b):
    if b.startswith(b"#bundle"):
        i=16; r=[]
        while i<len(b):
            n=struct.unpack(">i",b[i:i+4])[0]; r+=parse(b[i+4:i+4+n]); i+=4+n
        return r
    a,i=rs(b,0); t,i=rs(b,i); args=[]
    for c in t[1:]:
        if c=="i": args.append(struct.unpack(">i",b[i:i+4])[0]); i+=4
        elif c=="f": args.append(round(struct.unpack(">f",b[i:i+4])[0],4)); i+=4
        elif c=="d": args.append(struct.unpack(">d",b[i:i+8])[0]); i+=8
        elif c=="h": args.append(struct.unpack(">q",b[i:i+8])[0]); i+=8
        elif c=="s": v,i=rs(b,i); args.append(v)
        elif c=="b": n=struct.unpack(">i",b[i:i+4])[0]; args.append(f"<blob {n}>"); i+=4+((n+3)&~3)
        elif c in "TF": args.append(c=="T")
    return [(a,t,args)]
while True:
    d,_=s.recvfrom(65535)
    try:
        for a,t,args in parse(d): out.write(f"{time.time():.3f}\t{a}\t{t}\t{json.dumps(args)}\n")
    except Exception as e: out.write(f"{time.time():.3f}\tERR\t{e}\n")
