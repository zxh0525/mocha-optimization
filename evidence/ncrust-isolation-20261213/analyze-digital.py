import wave,json,re
from pathlib import Path
import numpy as np
out=Path(__file__).parent
capture=json.loads((out/'capture.json').read_text())
with wave.open(str(out/'ncrust-digital.wav'),'rb') as f:
 rate=f.getframerate();channels=f.getnchannels();pcm=np.frombuffer(f.readframes(f.getnframes()),dtype='<i2').reshape(-1,channels)
x=pcm.astype(np.float32)/32768
report={'capture':capture,'sample_rate':rate,'channels':channels,'duration_seconds':len(x)/rate,'rms':float(np.sqrt(np.mean(x*x))),'peak':float(np.max(np.abs(x))),'fullscale_samples':int(np.sum(np.abs(pcm.astype(np.int32))>=32767))}
phases=json.loads((out/'comparison.json').read_text())
start=capture['startElapsedMs']/1000
segments={}
for row in phases:
 t0=float(row['before']['elapsed'])-start;t1=float(row['after']['elapsed'])-start
 seg=x[max(0,int((t0+4)*rate)):min(len(x),int((t1-3)*rate))]
 segments[row['label']]=seg
 report[row['label']]={'record_start_seconds':t0,'record_end_seconds':t1,'samples':len(seg),'rms':float(np.sqrt(np.mean(seg*seg))) if len(seg) else None,'peak':float(np.max(np.abs(seg))) if len(seg) else None,'consecutive_allzero_ms_max':None}
 if len(seg):
  z=np.all(seg==0,axis=1);ed=np.diff(np.r_[False,z,False].astype(np.int8));lengths=np.where(ed==-1)[0]-np.where(ed==1)[0]
  report[row['label']]['consecutive_allzero_ms_max']=float(lengths.max()/rate*1000) if len(lengths) else 0
# Align a 10-second interior reference to ±2-second windows in the other repetitions.
a=segments['A1-home'];n=10*rate
for key in ['B-screenoff','A2-home']:
 b=segments[key]
 if len(a)<20*rate or len(b)<27*rate:continue
 ref=a[10*rate:20*rate];search=b[3*rate:27*rate]
 step=8;u=ref[::step].mean(axis=1);v=search[::step].mean(axis=1)
 u=u-u.mean();v=v-v.mean();N=1<<(len(u)+len(v)-1).bit_length()
 corr=np.fft.irfft(np.fft.rfft(v,N)*np.conj(np.fft.rfft(u,N)),N)[:len(v)-len(u)+1]
 energy=np.r_[0.,np.cumsum(v.astype(np.float64)**2)]
 norm=np.sqrt(np.sum(u.astype(np.float64)**2)*(energy[len(u):]-energy[:-len(u)]))
 scores=corr/np.maximum(norm,1e-20);lag=int(np.argmax(scores))*step
 # refine within one decimation step using both channels
 best=None
 ref64=ref.astype(np.float64)
 for k in range(max(0,lag-step),min(len(search)-n,lag+step)+1):
  block=search[k:k+n].astype(np.float64)
  score=float(np.sum(ref64*block)/max(1e-20,np.sqrt(np.sum(ref64*ref64)*np.sum(block*block))))
  if best is None or score>best[0]:best=(score,k)
 score,k=best;block=search[k:k+n];gain=float(np.sum(ref64*block)/max(1e-20,np.sum(ref64*ref64)))
 residual=block-gain*ref
 report['aligned_'+key]={'correlation':score,'lag_seconds_in_search':k/rate,'gain':gain,'residual_rms':float(np.sqrt(np.mean(residual*residual))),'residual_peak':float(np.max(np.abs(residual))),'note':'采集/重采样相位差与寻址精度会影响残差；残差不是爆裂声计数'}
trace=(out/'xrun-trace.txt').read_text() if (out/'xrun-trace.txt').exists() else ''
report['kernel_xrun_lines']=[s for s in trace.splitlines() if re.search(r'\bxrun\s*(?:<|\()',s)]
(out/'digital-analysis.json').write_text(json.dumps(report,ensure_ascii=False,indent=2));print(json.dumps(report,ensure_ascii=False,indent=2))
