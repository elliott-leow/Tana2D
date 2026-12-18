#!/usr/bin/env python3
"""From the repo root on macOS, run uv run --with pillow --with numpy python docs/video/render.py
Requires ffmpeg. All artwork and sound are generated locally. No desktop capture.
"""
from functools import lru_cache
from pathlib import Path
import math
import subprocess
import sys
import wave

import numpy as np
from PIL import Image, ImageDraw, ImageFont, ImageFilter

OUT = Path(__file__).resolve().parent
TMP = OUT.parents[1] / 'build' / 'video'
TMP.mkdir(exist_ok=True, parents=True)
W, H, FPS, BEAT = 1920, 1080, 24, 4
SW, SH = 1752, 666
INK, MUTED, GREEN, BLUE = '#142d37', '#526975', '#baffc4', '#1f66fc'
WHITE = '#fffdf8'
MOD = 'Ctrl Option Cmd '
SCENES = [
    ('Tana2D', 'Keep every project in reach, even when your screen fills up.'),
    ('Move across the workspace', 'Swipe with three fingers to pan. Bring them together to zoom out.'),
    ('See the whole desk', 'Show the workspace, then click a window to open it at 100%.'),
    ('Find an offscreen window', 'Type an app or title in Find. Press Return before clicking in the app.'),
    ('Retrace your steps', 'Go back to your last view or forward to the next one.'),
    ('Save a view', 'Name a view and press Return. Recall it later from the same display.'),
    ('Borrow a window', 'In Find, press Option + Return to work side by side. Send it back when done.'),
    ('Line up two windows', 'Drag the title bar slowly to snap. Pause over a window, then release to tile.'),
    ('Share the space', 'Drag the seam between two ungrouped tiles to resize both.'),
    ('Carry a window farther', 'Start a title-bar drag. Hold Space for an overview, then release the mouse to drop.'),
    ('Move a set together', 'Mark each window or Shift-click in workspace mode. Group them and drag one.'),
    ('Choose what to tile', 'Tile your selection, clear the marks, or tile everything on this screen.'),
    ('Clean up the gaps', 'Tidy brings scattered windows closer. Undo restores the arrangement.'),
    ('Make room to focus', 'Maximize the active window. Press the same keys again to restore the layout.'),
    ('Drop a download', 'Drag the file itself from Firefox. Keep holding until the receiving app accepts it.'),
    ('Keep your place', 'Typing holds focus. Once you pause, settle the pointer over the next window.'),
    ('More shortcuts', 'Pause here for the defaults. Open Commands to explore more.'),
]
DURATION = len(SCENES) * BEAT
NAMES = ['Firefox', 'Notes', 'Editor', 'Files', 'Calendar', 'Design']

@lru_cache(None)
def font(size, face=2):
    return ImageFont.truetype('/System/Library/Fonts/Avenir Next.ttc', size, index=face)

def text(d, pos, value, size, color=INK, face=2, anchor='lm'):
    d.text(pos, value, fill=color, font=font(size,face), anchor=anchor)

def box(d, r, color, radius=18, border=None, line=1):
    d.rounded_rectangle(tuple(round(x) for x in r), radius, fill=color, outline=border, width=line)

def ease(x, start=0, end=1):
    a = max(0, min(1, (x-start)/(end-start)))
    return a*a*(3-2*a)

def blend(a,b,k):
    return tuple(round(x+(y-x)*k) for x,y in zip(a,b))

def travel(rects, target, k):
    return [blend(a,b,k) for a,b in zip(rects,target)]

def landscape(w,h):
    art = Image.new('RGB',(w,h))
    d = ImageDraw.Draw(art)
    for y in range(h):
        d.line((0,y,w,y), fill=blend((136,186,231),(255,202,166),ease(y/h,0,.8)))
    r = int(.24*h)
    x,y = int(.69*w),int(.39*h)
    d.ellipse((x-r,y-r,x+r,y+r), fill='#fff1b2')
    for j, color in enumerate(['#988cbb','#726997','#4e547e','#233f58']):
        wave = [(x, int(h*(.54+j*.128+.095*math.sin(7*x/w+2*j)+.041*math.cos(16*x/w-j))))
                for x in range(0,w+5,4)]
        d.polygon([(0,h),*wave,(w,h)], fill=color)
    return art

ART = landscape(1280,540)
def window(kind):
    im = Image.new('RGB',(800,500),'#f9fafc')
    d = ImageDraw.Draw(im)
    d.rectangle((0,0,800,62),fill='#e8ecf0')
    for j,c in enumerate(('#ff635b','#ffbd40','#28c745')):
        d.ellipse((24+j*30,22,42+j*30,40),fill=c)
    text(d,(400,32),NAMES[kind],26,anchor='mm')
    if kind == 0:
        box(d,(65,76,735,112),'#e8ecee')
        text(d,(400,94),'fieldguide.example',21,MUTED,anchor='mm')
        im.paste(ART.resize((800,338)),(0,124))
        text(d,(47,352),'The highlands',63,WHITE,0)
        text(d,(50,417),'FIELD GUIDE     /     ISSUE  04',22,WHITE)
    elif kind == 1:
        d.rectangle((0,62,800,500),fill='#fffae8')
        text(d,(55,140),'Field notes',53,face=0)
        for j,task in enumerate(('Check the route','Download the map','Pack the camera','Meet at the station')):
            y = 219+j*67
            d.ellipse((56,y-16,88,y+16),fill='#ffcb58' if j<2 else None,outline='#cc923a',width=3)
            if j<2: d.line((63,y,70,y+8,82,y-7),fill=INK,width=4)
            text(d,(115,y),task,33,face=5)
    elif kind == 2:
        d.rectangle((0,62,800,500),fill='#203744')
        for j,title in enumerate(('const trip = {','    name: "Highlands",','    days: 4,','    stops: [ "Lake", "Peak" ]','}', '', 'drawRoute(trip)')):
            text(d,(37,124+j*52),str(j+1),25,'#84a2ae')
            text(d,(93,124+j*52),title,33,['#b7b7ff','#ffda9b',GREEN][j%3],5)
    elif kind == 3:
        text(d,(52,134),'Trip folder',42,face=0)
        for j,name in enumerate(('Photos','Routes','Journal')):
            x = 47+243*j
            box(d,(x,223,x+85,310),'#529ee4',10)
            box(d,(x,242,x+186,367),'#7acbfa',12)
            text(d,(x+93,408),name,29,anchor='mm')
    elif kind == 4:
        text(d,(50,132),'September',48,'#df5a49',0)
        for j in range(28):
            x,y = 91+j%7*103,220+j//7*71
            if j==16: d.ellipse((x-29,y-29,x+29,y+29),fill='#ff7366')
            text(d,(x,y),str(j+1),33,anchor='mm')
    else:
        d.rectangle((0,62,800,500),fill='#e3d9fa')
        for j,c in enumerate(('#6559b9','#f97e5f','#f8c640')):
            x=120+j*174
            d.ellipse((x,155,x+229,384),fill=c)
    return im

APPS = [window(n) for n in range(6)]
@lru_cache(65)
def surface(kind,w,h):
    im = Image.new('RGBA',(w+80,h+80))
    d = ImageDraw.Draw(im)
    box(d,(39,54,w+41,h+53),'#17233e65',21)
    im = im.filter(ImageFilter.GaussianBlur(15))
    mask = Image.new('L',(w,h))
    box(ImageDraw.Draw(mask),(0,0,w-1,h-1),255,min(22,w//24))
    # Keep type and artwork proportional as the window changes shape.
    plane = Image.new('RGB',(w,h),APPS[kind].getpixel((1,495)))
    k = min(w/800,h/500)
    width,height = round(800*k),round(500*k)
    plane.paste('#e8ecf0',(0,0,w,round(62*k)))
    plane.paste(APPS[kind].resize((width,height),Image.Resampling.BICUBIC),((w-width)//2,0))
    im.paste(plane,(40,40),mask)
    return im

def tile(im,kind,r,marked=False,active=False,label=False):
    x,y,w,h = r
    if x>SW+40 or x+w< -40 or y>SH+40 or y+h< -40: return
    obj = surface(kind,w,h)
    im.paste(obj,(x-40,y-40),obj)
    d = ImageDraw.Draw(im)
    if marked or active:
        box(d,(x-5,y-5,x+w+4,y+h+4),None,24,BLUE if marked else INK,6)
    if marked:
        d.ellipse((x+w-31,y-14,x+w+14,y+31),fill=BLUE)
        d.line((x+w-21,y+7,x+w-11,y+17,x+w+5,y-1),fill='white',width=5)
    if label:
        name = NAMES[kind]
        mid = x+w//2
        a = round(font(26).getlength(name)/2)+25
        box(d,(mid-a,y-7,mid+a,y+43),INK,25)
        text(d,(mid,y+18),name,26,WHITE,anchor='mm')

def pointer(d,x,y,held=False):
    x,y = round(x),round(y)
    if held:
        d.ellipse((x-30,y-30,x+30,y+30),outline=BLUE,width=6)
    pts=[(x+a,y+b) for a,b in [(0,0),(4,58),(20,44),(34,69),(47,62),(33,38),(56,36),(0,0)]]
    d.polygon(pts,fill='#122334')
    d.line(pts,fill=WHITE,width=4,joint='curve')

def palette(d,name,value,result,hint):
    box(d,(408,166,1344,515),'#102732',30,'#78959f',3)
    text(d,(456,222),name,32,GREEN)
    box(d,(450,266,1302,351),'#f5f7f8',14)
    text(d,(480,307),value+'|',38,INK,5)
    box(d,(450,373,1302,469),'#2d525b',14)
    text(d,(480,421),result,34,WHITE)
    text(d,(1275,421),hint,29,'#c9ebdf',5,'rm')

PAIR = [(38,66,820,525),(885,66,820,525)]
SPLIT = [(22,20,844,626),(886,20,844,626)]
OVERVIEW = [(95+530*(j%3),33+308*(j//3),500,286) for j in range(6)]
SCATTER = [(54,62,512,320),(676,258,512,320),(1280,43,424,265)]
COLS = [(22+j*575,24,558,618) for j in range(3)]
FILL = (42,22,1668,622)

def stage(i,u):
    im = Image.new('RGB',(SW,SH),'#cbddee')
    d = ImageDraw.Draw(im)
    for x in range(19,SW,43):
        for y in range(13,SH,43):
            d.ellipse((x-2,y-2,x+2,y+2),fill='#aec3d8')
    def e(a,b): return ease(u,a,b)
    def put(rects,kinds=None,marks=(),focus=-1,labels=False):
        for j,r in enumerate(rects):
            tile(im,kinds[j] if kinds else j,r,j in marks,j==focus,labels)
    def key(chord,action): return im,chord,action
    if i==0:
        r = [(120+120*j,50+32*j,800,500) for j in range(6)]
        for j in reversed(range(6)):
            tile(im,j,blend(r[j],OVERVIEW[j],e(.35+j*.16,1.7+j*.16)),label=u>2.6)
        return key('Ctrl Option Cmd','These three keys together are called Mod.')
    if i==1:
        x = round(860*e(.35,1.65))
        wide = [(p[0]-x,p[1]-270,810,510) for p in [(920*j+40,340+580*k) for k in range(2) for j in range(3)]]
        put(travel(wide,OVERVIEW,e(2.2,3.55)),labels=u>3.25)
        for j in range(3):
            cx = 990-240*e(.35,1.65)+(j-1)*(97-55*e(2.2,3.55))
            cy = 458-(j%2)*21
            d.ellipse((cx-20,cy-20,cx+20,cy+20),fill=INK,outline=GREEN,width=4)
        return key('3 fingers','Swipe to pan' if u<2 else 'Pinch to zoom the workspace')
    if i==2:
        k = e(.3,1.35)
        before = PAIR+[(1770,66,820,525)]+[(50+875*j,750,820,525) for j in range(3)]
        after = [(r[0]-1760,r[1]-690,r[2],r[3]) for r in before]
        after[5] = (466,69,820,525)
        put(travel(travel(before,OVERVIEW,k),after,e(2.56,3.62)),labels=1.22<u<2.65)
        pointer(d,*blend((867,290),(1340,482),e(1.1,2.3)),2.3<u<2.65)
        return key(MOD+'Return','Show workspace') if u<2 else key('Click','Enter Design at 100%')
    if i==3:
        shift = round(1752*e(2.5,3.58))
        put([(x-shift,y,w,h) for x,y,w,h in PAIR]+[(2218-shift,66,820,525)],[0,1,2],focus=2 if u>3.55 else -1)
        if .2<u<2.52:
            palette(d,'Find a window','editor'[:int(e(.43,1.68)*6)],'Editor     /     Route','1 screen right')
        return key(MOD+'W','Find by app or title') if u<2 else key('Return','Reveal the selected window')
    if i==4:
        shift = round(1752*(1-e(.38,1.53)+e(2.37,3.55)))
        put([(x-shift,y,w,h) for x,y,w,h in PAIR]+[(2218-shift,66,820,525)],[0,1,2])
        return key(MOD+'B','Back') if u<2 else key(MOD+'N','Forward')
    if i==5:
        shift = round(1752*(e(1.43,2.1)-e(2.99,3.71)))
        put([(x-shift,y,w,h) for x,y,w,h in PAIR]+[(2218-shift,66,820,525)],[0,1,2])
        if u<1.4: palette(d,'Save view','Trip'[:int(e(.1,1)*4)],'Trip','Return to save')
        if 2.04<u<3: palette(d,'Recall view','Trip','Trip','100%')
        return key(MOD+'D','Name this view') if u<2 else key(MOD+'J','Select a saved view and press Return')
    if i==6:
        k = e(.99,1.68)-e(2.86,3.57)
        put(travel([(466,67,820,525),(1850,67,820,525)],SPLIT,k),[0,1])
        if u<1: palette(d,'Find a window','Notes','Notes     /     Field notes','1 screen right')
        if u<1: return key(MOD+'W','Find a second window')
        return key('Option Return','Summon beside Firefox') if u<2.55 else key(MOD+'U','Return both windows')
    if i==7:
        a = (90,115,640,400)
        b = (954,115,640,400)
        drag = blend(blend(a,(294,115,640,400),e(.16,1.02)),(887,212,640,400),e(1.38,2.28))
        k = e(2.97,3.64)
        tile(im,1,blend(b,SPLIT[1],k))
        tile(im,0,blend(drag,SPLIT[0],k))
        if .9<u<1.45: box(d,(937,119,951,512),BLUE,6)
        if 2.44<u<2.98: box(d,(22,20,866,646),None,18,BLUE,9)
        if u<3.3: pointer(d,drag[0]+240,drag[1]+23,u<3)
        if u<1.45: return key('Drag','Slow down near an edge to snap')
        return key('Pause','Hover over the left half of Notes') if u<2.9 else key('Release','Tile side by side')
    if i==8:
        dx = round(270*e(.52,2.15))
        other = round(270*e(2.15,2.55))
        right = (886+other,20,844-other,626)
        tile(im,1,right)
        tile(im,0,(22,20,844+dx,626))
        box(d,(869+dx,27,883+dx,640),BLUE,6)
        pointer(d,875+dx,318,.35<u<2.15)
        return key('Drag','Move the shared edge') if u<2.15 else key('Release','The other tile fills the remaining space')
    if i==9:
        k = e(.62,1.58)
        moved = e(1.62,3.16)
        before = PAIR+[(1770,66,820,525),(50,750,820,525),(925,750,820,525)]
        slots = travel(before,OVERVIEW[:5],k)
        carry = blend(blend((38,66,820,525),(234,46,500,286),k),OVERVIEW[5],moved)
        put(slots[1:],[1,2,3,4],labels=u>1.5)
        tile(im,0,carry,active=True)
        pointer(d,carry[0]+186,carry[1]+19,u<3.36)
        if u<.65: return key('Drag','Take the title bar')
        return key('Space','Hold while dragging to zoom out') if u<3.18 else key('Release','Drop the window here')
    if i==10:
        dx,dy = blend((0,0),(160,125),e(2.35,3.56))
        pair = [(114+dx,74+dy,590,375),(733+dx,74+dy,590,375)]
        put(pair,marks=[0,1] if u>.96 else [0])
        pointer(d,round(360+610*e(.45,.96))+dx,98+dy,2.28<u<3.63)
        return key(MOD+'M','Mark each focused window') if u<1.88 else key(MOD+'G','Group or ungroup the marked set')
    if i==11:
        r = travel(SCATTER,SPLIT+SCATTER[2:],e(.2,1))
        r = travel(r,COLS,e(2.72,3.48))
        # The two marked windows fill the view. The third keeps its
        # previous position behind them until all three are tiled.
        tile(im,2,r[2])
        put(r[:2],marks=[0,1] if u<1.59 else [])
        if u<1.53: return key(MOD+'Shift E','Tile the marked windows')
        return key(MOD+'Shift M','Clear selection') if u<2.62 else key(MOD+'E','Tile this screen')
    if i==12:
        packed = [(144,258,512,320),SCATTER[1],(1208,258,424,265)]
        put(travel(SCATTER,packed,e(.45,1.52)-e(2.42,3.56)),focus=1)
        return key(MOD+'A','Tidy the workspace') if u<2 else key(MOD+'Z','Undo the last arrangement')
    if i==13:
        k = e(.36,1.36)-e(2.52,3.52)
        put(travel(PAIR,[FILL,(1832,66,820,525)],k))
        return key('Cmd Shift Return','Maximize' if u<2 else 'Restore')
    if i==14:
        put(PAIR,[0,3])
        k = e(.68,3.1)
        if u<1.18:
            box(d,(288,127,827,320),WHITE,19,'#abbccc',2)
            text(d,(322,178),'Downloads',31)
            box(d,(314,219,792,294),'#deeafb',13)
            text(d,(343,255),'Map.pdf',30)
        x,y = blend((454,256),(1270,478),k)
        if u>2.46: box(d,(881,62,1709,595),None,22,BLUE,6)
        if .61<u<3.16:
            box(d,(x-62,y-30,x+147,y+32),BLUE,13)
            text(d,(x+42,y),'Map.pdf',29,WHITE,anchor='mm')
        if u>=3.16:
            box(d,(1110,483,1491,549),INK,16)
            text(d,(1300,516),'Map.pdf added',29,GREEN,anchor='mm')
        pointer(d,x,y,.61<u<3.16)
        return key('Drag','Keep holding across the gap') if u<2.9 else key('Release','Drop into the open folder')
    if i==15:
        put(PAIR,[1,2],focus=0 if u<2.7 else 1)
        phrase = ' / Friday'[:round(9*e(.04,2.18))]
        text(d,(402,212),phrase,38,MUTED)
        if u<2.32 and int(u*4)%2==0:
            x = 403+font(38).getlength(phrase)
            d.line((x,188,x,237),fill=BLUE,width=4)
        pointer(d,*blend((375,310),(1215,360),e(.3,1.2)))
        return key('Type','Keep typing in Notes') if u<2.28 else key('Hover','Pause over Editor to focus it')
    im.paste(INK,(0,0,SW,SH))
    rows = [
        [('Mod + W','Find a window'),('Mod + Return','Show workspace'),('Mod + 0','Actual size'),('Mod + F','Fit focused'),('Mod + C','Center'),('Mod + H','Home'),('Mod + Tab','Previous window')],
        [('Mod + Arrow','Focus'),('Mod + Shift + Arrow','Move'),('Mod + Space','Toggle float'),('Mod + R','Cycle width'),('Mod + Q','Close window'),('F11','Fullscreen'),('Cmd + Shift + W','Browser')],
        [('Mod + T','Terminal'),('Mod + Shift + P','Pause or resume'),('Mod + Shift + R','Reload config'),('Four fingers up','Workspace'),('Four fingers down','Center'),('Two-finger pinch','Zoom or app pinch'),('Cmd + drag','Skip snapping')],
    ]
    for j,items in enumerate(rows):
        x=40+j*570
        text(d,(x,65),['NAVIGATE','WINDOWS','TOOLS & GESTURES'][j],26,GREEN,0)
        for l,(chord,action) in enumerate(items):
            y=150+l*72
            text(d,(x,y),chord,26,WHITE)
            text(d,(x+287,y),action,25,'#c6dceb',5)
    return key(MOD+'P','Open Commands')

def frame(t):
    i = int(t//BEAT)
    title,description = SCENES[i]
    board,keys,action = stage(i,t%BEAT)
    pic = Image.new('RGB',(W,H),'#f6f5ee')
    d = ImageDraw.Draw(pic)
    text(d,(84,82),title,73,face=0)
    text(d,(86,165),description,35,MUTED,5)
    assert font(35,5).getlength(description)<SW, description
    text(d,(1836,69),'TANA2D    /    ILLUSTRATED TOUR',25,MUTED,0,'rm')
    text(d,(1836,113),f'{i+1:02d}   /   {len(SCENES):02d}',26,INK,2,'rm')
    mask = Image.new('L',(SW,SH))
    box(ImageDraw.Draw(mask),(0,0,SW-1,SH-1),255,33)
    pic.paste(board,(84,219),mask)
    box(d,(84,912,1836,1044),INK,31)
    x=121
    for name in ([keys] if keys=='3 fingers' else keys.split()):
        w=max(80,round(font(34,0).getlength(name))+49)
        box(d,(x,944,x+w,1021),'#628984',16)
        box(d,(x,938,x+w,1014),GREEN,16)
        text(d,(x+w//2,977),name,34,INK,0,'mm')
        x+=w+16
    assert x+font(37).getlength(action)+46<1800, action
    text(d,(x+34,978),action,37,WHITE)
    d.rectangle((0,H-8,W*t/DURATION,H),fill=BLUE)
    return pic

def score():
    sr = 48000
    sound = np.zeros((DURATION*sr,2))
    rng = np.random.default_rng(41)
    def tone(start,note,dur,level,pan=0,noise=False):
        s = round(sr*start)
        n = min(len(sound)-s,round(sr*dur))
        t = np.arange(n)/sr
        f = 440*2**((note-69)/12)
        a = np.sin(2*np.pi*f*t) + .22*np.sin(4*np.pi*f*t) + .08*np.sin(6*np.pi*f*t)
        if noise:
            a = np.diff(rng.standard_normal(n+1))*.25
        a *= level*np.exp(-4*t/dur)*np.minimum(1,t*100)*np.minimum(1,(dur-t)*32)
        sound[s:s+n]+=a[:,None]*np.array((1-pan,1+pan))
    chords=[(41,57,60,64,67),(45,57,60,64,71),(48,55,59,62,67),(43,55,59,62,69)]
    for i in range(DURATION//2):
        start = 2*i
        bass,*notes = chords[i%4]
        for j,n in enumerate(notes):
            tone(start+j*.025,n,2.8,.081,(j-1.5)*.26)
        tone(start,bass,1.65,.18)
        if i%8!=7: tone(start+1.25,bass+12,.64,.08)
        for j,idx in enumerate(([3,2,1,2],[1,2,3,2],[2,0,1,2],[0,1,2,3])[i%4]):
            if (j+i)%5==0: continue
            at=start+(.25,.75,1,1.625)[j]
            tone(at,notes[idx]+12,.86,.064,.25)
            tone(at+.1875,notes[idx]+12,.72,.019,-.35)
        if 1<i<DURATION//2-2:
            for j in range(4):
                tone(start+j*.5,35,.29,.135)
                tone(start+j*.5+.25,80,.10,.061,-.26,True)
                if j%2: tone(start+j*.5,80,.18,.098,.19,True)
    sound[-sr*2:] *= np.linspace(1,0,sr*2)[:,None]
    with wave.open(str(TMP/'score.wav'),'wb') as output:
        output.setparams((2,2,sr,len(sound),'NONE','not compressed'))
        output.writeframes((sound/np.abs(sound).max()*26000).astype('<i2').tobytes())

def stamp(n):
    return f'{n//60:02d}:{n%60:02d}.000'

def render():
    sheet = Image.new('RGB',(3*512,6*288),INK)
    for i in range(len(SCENES)):
        sheet.paste(frame(i*BEAT+2.65).resize((512,288)),((i%3)*512,(i//3)*288))
        for t in (.25,1.5,3.75):
            frame(i*BEAT+t)
    sheet.save(TMP/'contact-sheet.jpg',quality=94)
    if '--preview' in sys.argv: return
    score()
    with (OUT/'tana2d-tour.vtt').open('w') as f:
        f.write('WEBVTT\n\n')
        for i,(title,desc) in enumerate(SCENES):
            steps=[]
            for tick in range(16):
                _,keys,action = stage(i,tick/4)
                chord = keys.replace(MOD,'Mod ').replace(' ',' + ') if keys!='3 fingers' else keys
                if not steps or steps[-1]!=(chord,action): steps.append((chord,action))
            caption = ' · '.join(k+'  '+a for k,a in steps)
            if i==1: caption='Swipe with three fingers to pan. Pinch to zoom.'
            if i==13: caption='Cmd + Shift + Return to maximize or restore.'
            f.write(f'{stamp(i*BEAT)} --> {stamp((i+1)*BEAT)} line:76%\n{title}\n{caption}\n\n')
    captions=OUT/'tana2d-tour.vtt'
    captions.write_text(captions.read_text().rstrip()+'\n')
    proc=subprocess.Popen(['ffmpeg','-y','-v','error','-f','rawvideo','-pix_fmt','rgb24','-s',f'{W}x{H}',
        '-r',str(FPS),'-i','-','-i',str(TMP/'score.wav'),'-c:v','libx264','-threads','5','-preset','fast',
        '-crf','17','-pix_fmt','yuv420p','-c:a','aac','-b:a','160k','-movflags','+faststart',
        '-metadata','title=Tana2D | A quick tour',str(OUT/'tana2d-tour.mp4')],stdin=subprocess.PIPE)
    for i in range(DURATION*FPS):
        proc.stdin.write(frame(i/FPS).tobytes())
    proc.stdin.close()
    if proc.wait(): raise RuntimeError('ffmpeg failed')

if __name__=='__main__':
    render()
