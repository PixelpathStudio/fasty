"""Fasty's own sky: puffy clouds built from lit, rounded puffs. Cool colours only.
Usage: python3 clouds.py <output folder>   (needs numpy and Pillow)"""
import numpy as np, sys, os
from PIL import Image
OUT=sys.argv[1]; os.makedirs(OUT,exist_ok=True)
def noise(h,w,cell,rng):
    gh,gw=int(h/cell)+3,int(w/cell)+3
    g=Image.fromarray((rng.random((gh,gw))*255).astype(np.uint8)).resize((int(gw*cell),int(gh*cell)),Image.BICUBIC)
    return np.asarray(g,np.float32)[:h,:w]/255-.5
def fbm(h,w,cell,rng,o=5):
    t=np.zeros((h,w),np.float32); a=1.
    for i in range(o): t+=a*noise(h,w,max(2,cell/2**i),rng); a*=.55
    return t
def box(a,r,ax):
    k=2*r+1; p=[(0,0),(0,0)]; p[ax]=(r+1,r); c=np.cumsum(np.pad(a.astype(np.float64),p,'edge'),ax)
    return ((c[k:]-c[:-k]) if ax==0 else (c[:,k:]-c[:,:-k]))/k
def blur(a,r):
    for _ in range(2): a=box(box(a,r,0),r,1)
    return a.astype(np.float32)
def cloud(name,w,h,seed,lobes,floor=None,q=80,shade=(176,199,232),detail=.72):
    """lobes: (cx, cy, rx, ry) in pixels; floor: y below which the bank is full."""
    rng=np.random.default_rng(seed); H=np.full((h,w),-1e3,np.float32)
    Y,X=np.mgrid[0:h,0:w].astype(np.float32)
    X=X+fbm(h,w,46,rng)*26*detail; Y=Y+fbm(h,w,46,rng)*26*detail
    puffs=[]
    for cx,cy,rx,ry in lobes:
        n=int(46*(rx*ry)**.5/110)+24
        for _ in range(n):
            a=rng.uniform(0,2*np.pi); d=rng.random()**.5
            r=(1-.62*d)*min(rx,ry)*rng.uniform(.42,.72)
            puffs.append((cx+np.cos(a)*d*rx,cy+np.sin(a)*d*ry*(1 if np.sin(a)<0 else .55),r,(1-d)*ry*.9))
    if floor is not None:
        for _ in range(int(w/11)):
            r=rng.uniform(34,92); puffs.append((rng.uniform(-40,w+40),floor+rng.uniform(0,1)**.8*(h-floor)+r*.55,r,rng.uniform(20,90)))
    for x,y,r,z in puffs:
        x0,x1,y0,y1=[int(v) for v in (max(0,x-r-32),min(w,x+r+32),max(0,y-r-32),min(h,y+r+32))]
        if x1<=x0 or y1<=y0: continue
        q2=r*r-(X[y0:y1,x0:x1]-x)**2-(Y[y0:y1,x0:x1]-y)**2
        s=np.where(q2>0,z+np.sqrt(np.maximum(q2,0)),-1e3); H[y0:y1,x0:x1]=np.maximum(H[y0:y1,x0:x1],s)
    m=(H>-900).astype(np.float32); low=H[H>-900].min(); H=np.where(H>-900,H,low)
    S=.45*blur(H,5)+.55*blur(H,13); gy,gx=np.gradient(S)                                    # sun: upper left
    nz=1/np.sqrt(1+gx*gx+gy*gy); lit=np.clip(.60*nz+.62*(gx*.45+gy*.80)*nz+.34,0,1)
    ao=np.clip((S-blur(H,26))/60,-1,.4)                                  # creases between puffs
    v=np.clip(lit+ao*.42,0,1); v=v*v*(3-2*v); v=blur(v,4)
    sh=np.array(shade,np.float32); rgb=sh+(255-sh)*v[...,None]**.8
    e=fbm(h,w,20,rng)*.5; a=np.clip(blur(m,7)*1.5-.34+e*np.clip(1-abs(blur(m,9)*2-1),0,1),0,1); a=blur(a,1)
    im=np.dstack([rgb,a*255]).clip(0,255).astype(np.uint8); im=Image.fromarray(im,'RGBA')
    im.save(f'{OUT}/{name}.webp',quality=q,method=6,alpha_quality=70); return im
back=cloud('cloud-back',1800,620,3,[(130,330,230,170),(560,430,210,130),(1130,420,230,130),(1640,300,250,190),(1430,430,180,110)],floor=470,shade=(168,193,230),q=72)
front=cloud('cloud-front',2000,560,8,[(40,300,280,200),(420,430,240,120),(1560,420,260,130),(1960,280,280,210)],floor=430,shade=(190,209,237),q=76)
puff=cloud('cloud-puff',820,360,21,[(410,215,190,105),(250,245,140,70),(580,240,150,75)],q=78,shade=(180,202,234))
for n in os.listdir(OUT): print(n,os.path.getsize(f'{OUT}/{n}')//1024,'KB')
if len(sys.argv)>2:
    g=np.linspace(0,1,900)[:,None,None]; top=np.array([255,255,255]);bot=np.array([158,190,232])
    sky=Image.fromarray(np.broadcast_to((top+(bot-top)*g),(900,1800,3)).astype(np.uint8)).convert('RGBA')
    sky.alpha_composite(back,(0,240)); sky.alpha_composite(puff,(160,30)); sky.alpha_composite(front.resize((1800,504)),(0,396)); sky.convert('RGB').resize((1200,600)).save(sys.argv[2])
