"""Minimal RV32I emitter for reproducible freestanding full-SoC test firmware."""
import struct
class Asm:
 def __init__(self,entry):self.entry=entry;self.words=[];self.labels={};self.fix=[];self.listing=[]
 def emit(self,w,t):self.listing.append({'address':self.entry+4*len(self.words),'instruction':t,'word':'%08x'%(w&0xffffffff)});self.words.append(w&0xffffffff)
 def label(self,n):assert n not in self.labels;self.labels[n]=len(self.words)*4
 def li(self,r,v):
  v&=0xffffffff;hi=((v+0x800)>>12)&0xfffff;lo=v&4095;self.emit((hi<<12)|(r<<7)|0x37,'lui x%d,0x%x'%(r,hi));self.addi(r,r,lo if lo<2048 else lo-4096)
 def addi(self,d,s,v):assert -2048<=v<2048;self.emit(((v&4095)<<20)|(s<<15)|(d<<7)|0x13,'addi x%d,x%d,%d'%(d,s,v))
 def lw(self,d,s,o=0):assert -2048<=o<2048;self.emit(((o&4095)<<20)|(s<<15)|(2<<12)|(d<<7)|3,'lw x%d,%d(x%d)'%(d,o,s))
 def sw(self,d,s,o=0):
  assert -2048<=o<2048;v=o&4095;self.emit(((v>>5)<<25)|(d<<20)|(s<<15)|(2<<12)|((v&31)<<7)|0x23,'sw x%d,%d(x%d)'%(d,o,s))
 def op(self,d,s,t,f=0):self.emit((t<<20)|(s<<15)|(f<<12)|(d<<7)|0x33,'op%d x%d,x%d,x%d'%(f,d,s,t))
 def andi(self,d,s,v):self.emit(((v&4095)<<20)|(s<<15)|(7<<12)|(d<<7)|0x13,'andi x%d,x%d,%d'%(d,s,v))
 def slli(self,d,s,v):self.emit((v<<20)|(s<<15)|(1<<12)|(d<<7)|0x13,'slli x%d,x%d,%d'%(d,s,v))
 def branch(self,s,t,label,f=1):self.fix.append((len(self.words),'b',label,s,t,f));self.emit(0,'branch%d x%d,x%d,%s'%(f,s,t,label))
 def jump(self,label,rd=0):self.fix.append((len(self.words),'j',label,rd,0,0));self.emit(0,'jal x%d,%s'%(rd,label))
 def fence(self):self.emit(0x0ff0000f,'fence iorw,iorw')
 def finish(self):
  for i,typ,n,s,t,f in self.fix:
   v=self.labels[n]-4*i
   if typ=='b':
    assert v%2==0 and -4096<=v<4096
    w=(((v>>12)&1)<<31)|(((v>>5)&63)<<25)|(t<<20)|(s<<15)|(f<<12)|(((v>>1)&15)<<8)|(((v>>11)&1)<<7)|0x63
   else:
    assert v%2==0 and -(1<<20)<=v<(1<<20)
    w=(((v>>20)&1)<<31)|(((v>>1)&1023)<<21)|(((v>>11)&1)<<20)|(((v>>12)&255)<<12)|(s<<7)|0x6f
   self.words[i]=w;self.listing[i]['word']='%08x'%w
  return b''.join(struct.pack('<I',w) for w in self.words)
