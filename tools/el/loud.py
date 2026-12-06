"""Выравнивает громкость MP3 голосов: цель -19 LUFS (как реплики Асаль audio/ekaterina), пик не выше -1 dBTP.
Использование: python3 tools/el/loud.py вход.mp3|wav выход.mp3 [--trim]"""
import sys,subprocess,re,tempfile,os
TARGET=-19.0
def measure(path):
    o=subprocess.run(['ffmpeg','-nostats','-i',path,'-af','ebur128=peak=true','-f','null','-'],capture_output=True,text=True).stderr
    I=re.findall(r'I:\s+(-?[\d.]+) LUFS',o);P=re.findall(r'Peak:\s+(-?[\d.inf]+) dBFS',o)
    I=float(I[-1]) if I else -70.0
    try:P=float(P[-1])
    except:P=0.0
    return I,P
def process(src,dst,trim=False):
    with tempfile.TemporaryDirectory() as d:
        w=os.path.join(d,'a.wav')
        af='silenceremove=start_periods=1:start_threshold=-50dB,areverse,silenceremove=start_periods=1:start_threshold=-50dB,areverse,adelay=60:all=1,apad=pad_dur=0.12' if trim else 'anull'
        subprocess.run(['ffmpeg','-v','error','-y','-i',src,'-af',af,'-ac','1','-ar','24000',w],check=True)
        I,P=measure(w)
        g=TARGET-I if I>-60 else -1.0-P
        g=min(g,-1.0-P) if P>-60 else g
        g=max(min(g,30),-10)
        subprocess.run(['ffmpeg','-v','error','-y','-i',w,'-af',f'volume={g:.2f}dB,alimiter=limit=0.89:level=false','-map_metadata','-1','-ac','1','-ar','24000','-b:a','48k',dst],check=True)
        return I,g
if __name__=='__main__':
    print(process(sys.argv[1],sys.argv[2],'--trim' in sys.argv))
