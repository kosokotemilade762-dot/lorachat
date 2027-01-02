import asyncio, json, os, time, hashlib, base64, secrets, sys
import websockets
from coincurve import PrivateKey
RELAYS="wss://relay.damus.io wss://nos.lol wss://relay.primal.net wss://relay.snort.social wss://nostr.mom wss://relay.nostr.band wss://offchain.pub wss://nostr.oxtr.dev wss://relay.nostr.net wss://nostr.bitcoiner.social wss://nostr-pub.wellorder.net wss://nostr.wine wss://purplerelay.com wss://relay.mostr.pub".split()
def event(kind,tag,val,exp=True):
    k=PrivateKey(); pub=k.public_key.format()[1:].hex(); now=int(time.time())
    tags=[[tag,val]]+([["expiration",str(now+86400)]] if exp else [])
    c=base64.b64encode(secrets.token_bytes(230)).decode()
    i=hashlib.sha256(json.dumps([0,pub,now,kind,tags,c],separators=(',',':'),ensure_ascii=False).encode()).digest()
    return dict(id=i.hex(),pubkey=pub,created_at=now,kind=kind,tags=tags,content=c,sig=k.sign_schnorr(i).hex())
async def read(ws,until,t=10):
    got=[]
    try:
        async with asyncio.timeout(t):
            while True:
                m=json.loads(await ws.recv()); got.append((time.time(),m))
                if until(m): break
    except Exception as e: got.append((time.time(),["ERR",type(e).__name__]))
    return got
async def query(url,f):
    try:
        async with websockets.connect(url,open_timeout=12) as ws:
            await ws.send(json.dumps(["REQ","q",f])); g=await read(ws,lambda m:m[0] in("EOSE","CLOSED"))
            return [m[2]["id"] for _,m in g if m[0]=="EVENT"],[m for _,m in g if m[0] not in("EVENT","EOSE")]
    except Exception as e: return [],[type(e).__name__+" "+str(e)[:80]]
async def one(url,boxes):
    out={}
    for name,(kind,tag,val) in boxes.items():
        try:
            async with websockets.connect(url,open_timeout=12) as a, websockets.connect(url,open_timeout=12) as b:
                await b.send(json.dumps(["REQ","live",{"kinds":[kind],"#"+tag:[val],"since":int(time.time())-60}]))
                pre=await read(b,lambda m:m[0] in("EOSE","CLOSED"))
                e=event(kind,tag,val); t=time.time(); await a.send(json.dumps(["EVENT",e]))
                ok=await read(a,lambda m:m[0]=="OK"); live=await read(b,lambda m:m[0]=="EVENT",6)
                okm=[m for _,m in ok if m[0] in("OK","ERR","NOTICE","AUTH")]
                l=[round(x-t,2) for x,m in live if m[0]=="EVENT"]
                out[name]=dict(id=e["id"],ok=okm[-1][1:] if okm else None,live=l,pre=[m for _,m in pre if m[0]!="EOSE"])
        except Exception as x: out[name]=dict(err=type(x).__name__+" "+str(x)[:80])
    return url,out
async def main():
    boxes={"own4117/p":(4117,"p",secrets.token_hex(32)),"own4117/t":(4117,"t",secrets.token_hex(32)),"gift1059/p":(1059,"p",secrets.token_hex(32))}
    res=dict(await asyncio.gather(*[one(u,boxes) for u in RELAYS]))
    async def check(label):
        print("==",label)
        for u in RELAYS:
            row=[]
            for n,(k,t,v) in boxes.items():
                ids,o=await query(u,{"kinds":[k],"#"+t:[v]}); row.append(f"{n}:{'KEPT' if res[u][n].get('id') in ids else 'no '+str(o)[:60]}")
            print(u," | ".join(row),flush=True)
    for u,o in res.items():
        for n,r in o.items(): print(u,n,json.dumps({k:v for k,v in r.items() if k!='id'})[:230])
    sys.stdout.flush()
    await asyncio.sleep(5); await check("after 5 s")
    await asyncio.sleep(3600); await check("after 1 h")
asyncio.run(main())
