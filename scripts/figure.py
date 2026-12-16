"""Reproduce the sample's vector signal plot. Requires ReportLab only when redesigning the example."""
import math
from pathlib import Path
from reportlab.pdfgen import canvas
from reportlab.lib.colors import HexColor

path = Path(__file__).resolve().parents[1] / "demo/figures/beats.pdf"
page = canvas.Canvas(str(path), pagesize=(400,143), invariant=True)
page.setTitle("Superposition of 16 Hz and 19 Hz tones")
page.setAuthor("Coset example")
def color(c):
    page.setStrokeColor(HexColor(c))
    page.setFillColor(HexColor(c))
def line(x,y,w,h,weight=.45):
    page.setLineWidth(weight)
    page.line(x,y,x+w,y+h)
page.setFont("Helvetica",8.5)
for x in range(7):
    px=21+61*x
    color('#DCE4E6')
    line(px,19,0,98)
    color('#677386')
    page.drawCentredString(px,6,f"{x/6:.2f}")
for y in range(-2,3):
    py=68+24.5*y
    color('#CFDADC' if y!=0 else '#91A5AA')
    line(21,py,366,0,.8 if y==0 else .45)
    color('#677386')
    page.drawRightString(14,py-2.8,str(y))
page.setLineJoin(1)
def curve(f,stroke,width):
    color(stroke)
    path=page.beginPath()
    for i in range(1601):
        t=i/1600
        (path.moveTo if i==0 else path.lineTo)(21+366*t,68+24.5*f(t))
    page.setLineWidth(width)
    page.drawPath(path,stroke=1,fill=0)
pi=math.pi
curve(lambda t: math.sin(32*pi*t)+math.sin(38*pi*t),'#087C78',1.45)
page.setDash(4,2)
for sign in [1,-1]:
    curve(lambda t:sign*2*abs(math.cos(3*pi*t)),'#C46A39',1.15)
page.setDash()
color('#087C78')
line(21,133,16,0,1.8)
color('#24363B')
page.drawString(42,130.3,"Combined signal")
color('#C46A39')
page.setDash(4,2)
line(124,133,16,0,1.45)
color('#24363B')
page.drawString(145,130.3,'Envelope')
page.drawRightString(387,130.3,'Time (s)')
page.save()
