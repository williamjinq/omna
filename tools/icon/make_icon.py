"""Omna app icon: three translucent acrylic rings. Run tools/make-icon.sh."""
import itertools, math, os, re, subprocess, sys
N=360
def pts(c, rx, ry, rot, sweep=0, inner=False):
    a=math.radians(rot); out=[]
    for i in range(N):
        t=2*math.pi*i/N; x,y=rx*math.cos(t),ry*math.sin(t)
        nx,ny=math.cos(t)/rx,math.sin(t)/ry
        X=c[0]+x*math.cos(a)-y*math.sin(a); Y=c[1]+x*math.sin(a)+y*math.cos(a)
        n=nx*math.sin(a)+ny*math.cos(a)             # does the edge face down?
        if inner and sweep:
            # What stays open is the hole seen through both faces: keep a point
            # of either outline only where it lies inside the other one.
            shift=sweep if n<0 else 0; dx,dy=X-c[0],Y+shift-c[1]-(0 if shift else sweep)
            u,v=dx*math.cos(a)+dy*math.sin(a),-dx*math.sin(a)+dy*math.cos(a)
            if (u/rx)**2+(v/ry)**2>1: continue
            Y+=shift
        elif sweep and n>0: Y+=sweep
        out.append((X,Y))
    return "M"+"L".join(f"{x:.1f} {y:.1f}" for x,y in out)+"Z"
def hexc(c): return tuple(int(c[i:i+2],16) for i in (1,3,5))
def out(c): return "#%02x%02x%02x"%tuple(max(0,min(255,round(v))) for v in c)
def mix(a,b,t): return out([x*(1-t)+y*t for x,y in zip(hexc(a),hexc(b))])
def mul(a,b): return out([x*y/255 for x,y in zip(hexc(a),hexc(b))])
def over(top,low): return mix(mix(top,low,.5),mul(top,low),.45)   # light through both sheets
def build(colors, edges, ring, plate=('#f8f7f5','#eeebe8')):
    H=34; W=[((398,672),252,240,-14),((545,552),256,248,8),((694,424),258,246,-18)]
    if ring: W=[((400,668),262,250,-14),((548,550),266,256,8),((696,428),268,254,-18)]
    F,S=[],[]
    for c,rx,ry,rot in W:
        f=pts(c,rx,ry,rot); s=pts(c,rx,ry,rot,H)
        if ring: f+=pts(c,rx*.52,ry*.52,rot); s+=pts(c,rx*.52,ry*.52,rot,H,True)
        F.append(f); S.append(s)
    sq="M345 48H755C945 48 1052 155 1052 345V755C1052 945 945 1052 755 1052H345C155 1052 48 945 48 755V345C48 155 155 48 345 48Z"
    o=['<svg xmlns="http://www.w3.org/2000/svg" viewBox="38 38 1024 1024" width="1024" height="1024"><defs>',
       f'<linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{plate[0]}"/><stop offset="1" stop-color="{plate[1]}"/></linearGradient><clipPath id="tile"><path d="{sq}"/></clipPath>']
    a=o.append
    for i in range(3):
        a(f'<path id="f{i}" d="{F[i]}" fill-rule="evenodd"/><path id="s{i}" d="{S[i]}" fill-rule="evenodd"/>')
        a(f'<clipPath id="cf{i}"><path d="{F[i]}" clip-rule="evenodd"/></clipPath><clipPath id="cs{i}"><path d="{S[i]}" clip-rule="evenodd"/></clipPath>')
        (cx,cy),r=W[i][0],W[i][1]; e=edges[i]
        a(f'<linearGradient id="e{i}" gradientUnits="userSpaceOnUse" x1="{cx-r*.8}" y1="{cy-r*.75}" x2="{cx+r*.75}" y2="{cy+r*.8}"><stop offset="0" stop-color="{e}"/><stop offset=".22" stop-color="{mix(e,colors[i],.3)}"/><stop offset=".5" stop-color="{mix(colors[i],"#ffffff",.25)}"/><stop offset=".8" stop-color="{mix(e,colors[i],.4)}"/><stop offset="1" stop-color="{e}"/></linearGradient>')
        a(f'<linearGradient id="h{i}" gradientUnits="userSpaceOnUse" x1="{cx-r*.5}" y1="{cy-r}" x2="{cx+r*.4}" y2="{cy+r}"><stop offset="0" stop-color="#fff" stop-opacity=".34"/><stop offset=".5" stop-color="#fff" stop-opacity=".05"/><stop offset="1" stop-color="{e}" stop-opacity=".12"/></linearGradient>')
    for n,d in (('b60',60),('b7',7),('b2',2),('b1',1)): a(f'<filter id="{n}" x="-60%" y="-60%" width="220%" height="220%"><feGaussianBlur stdDeviation="{d}"/></filter>')
    a('</defs>'); a(f'<path d="{sq}" fill="url(#bg)"/><g clip-path="url(#tile)">')
    a(f'<g filter="url(#b60)"><ellipse cx="455" cy="935" rx="250" ry="62" fill="{edges[0]}" opacity=".26"/><ellipse cx="800" cy="735" rx="170" ry="100" fill="{edges[2]}" opacity=".2"/></g>')
    a(f'<path d="{sq}" fill="none" stroke="#fff" stroke-width="10" opacity=".9" filter="url(#b1)"/></g>')
    U=lambda i,x:f'<use href="#{i}" {x}/>'
    def clip(cs,b):
        for c in cs: b=f'<g clip-path="url(#{c})">{b}</g>'
        return b
    def blend(k,sub):
        c=colors[sub[0]]
        for j in list(sub[1:])+[k]: c=over(colors[j],c)
        return c
    for k in range(3):
        subs=[s for n in range(k+1) for s in itertools.combinations(range(k),n)]
        # its thickness, refracted in the sheets below
        for j in range(k): a(clip([f'cf{j}'],f'<g transform="translate(20 34)">{U(f"s{k}",f"""fill="{edges[j]}" opacity=".3" filter="url(#b2)" """)}</g>'))
        for s in subs:                                                        # side wall, then face
            c=blend(k,s) if s else colors[k]
            a(clip([f'cs{j}' for j in s],U(f's{k}',f'fill="{mix(c,edges[k],.55)}"')))
        for s in subs:
            c=blend(k,s) if s else colors[k]
            a(clip([f'cs{j}' for j in s],U(f'f{k}',f'fill="{c}"')))
        a(U(f'f{k}',f'fill="url(#h{k})"'))
        for j in range(k):                                                    # edges of lower sheets seen through this one
            a(clip([f'cf{k}'],U(f's{j}',f'fill="none" stroke="{mix(edges[j],colors[k],.35)}" stroke-width="9" opacity=".6" filter="url(#b2)"')))
        a(clip([f'cs{k}'],U(f's{k}',f'fill="none" stroke="{edges[k]}" stroke-width="30" opacity=".22" filter="url(#b7)"')))
        a(clip([f'cs{k}'],U(f's{k}',f'fill="none" stroke="url(#e{k})" stroke-width="13" filter="url(#b1)"')))
        a(clip([f'cf{k}'],U(f'f{k}','fill="none" stroke="#fff" stroke-width="7" opacity=".4" filter="url(#b1)"')))
    a('</svg>'); return '\n'.join(o)

COLORS,EDGES=['#ea9395','#f1c377','#f7eda2'],['#d5434a','#dc5a3c','#e0913a']
SQ="M345 48H755C945 48 1052 155 1052 345V755C1052 945 945 1052 755 1052H345C155 1052 48 945 48 755V345C48 155 155 48 345 48Z"
SHADOW='<filter id="drop" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="14"/></filter>'
def canvas(body, defs=''):
    """Puts the 1004-wide tile on Apple's grid: 824 of 1024, with a soft shadow."""
    t=f'translate(100 100) scale({824/1004:.5f}) translate(-48 -48)'
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024"><defs>{SHADOW}{defs}</defs>'
            f'<g transform="{t}"><path d="{SQ}" transform="translate(0 14)" fill="#000" opacity=".3" filter="url(#drop)"/>{body}</g></svg>')
def full():
    svg=build(COLORS,EDGES,True)
    return canvas(re.sub(r'</?svg[^>]*>','',svg))
def small(width, r):
    """16 and 32 px: flat, thicker rings; thickness and highlights would only blur."""
    strong=['#e8595f','#f2a03d','#f3cf4a']
    rings=''.join(f'<circle cx="{x}" cy="{y}" r="{r}" fill="none" stroke="{c}" stroke-width="{width}" style="mix-blend-mode:multiply"/>'
                  for (x,y),c in zip([(385,700),(550,550),(715,400)],strong))
    return canvas(f'<path d="{SQ}" fill="#fbfaf8"/><g style="isolation:isolate">{rings}</g>')
def main(folder):
    iconset=os.path.join(folder,'AppIcon.iconset'); os.makedirs(iconset,exist_ok=True)
    art={'full':full(),'s32':small(110,185),'s16':small(125,185)}
    for k,v in art.items(): open(os.path.join(folder,k+'.svg'),'w').write(v)
    for pt in (16,32,128,256,512):
        for scale in (1,2):
            px=pt*scale; src='s16' if px==16 else 's32' if px==32 else 'full'
            name=f'icon_{pt}x{pt}'+('@2x' if scale==2 else '')+'.png'
            subprocess.run(['rsvg-convert','-w',str(px),'-h',str(px),os.path.join(folder,src+'.svg'),'-o',os.path.join(iconset,name)],check=True)
main(sys.argv[1])
