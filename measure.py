"""Run in parent of Git checkout repo/. Usage: python3 measure.py base=<ref> [candidate=<ref> ...]"""
import hashlib, io, json, os, re, statistics, subprocess, sys, tarfile
from pathlib import Path
def run(*args, **kw):
    return subprocess.check_output(args, **kw)
socket = run('docker','context','inspect','--format','{{.Endpoints.docker.Host}}').decode().strip().split('unix://')[1]
sandbox = ['docker','run','--rm','--network','none','--cpus','1','--memory','512m','--pids-limit','500']
counts = dict(builds=0, verified=0, gates=0, pairs=0, package_runs=0, errors=0)
def measure(label,ref,i):
    tag = 'vhill1219:'+label+str(i)
    data = run('git','-C','repo','archive',ref)
    tf = tarfile.open(fileobj=io.BytesIO(data))
    key = 'README.md' if i == 'control' else 'cache-policy.vcl'
    src = tf.extractfile(key).read()
    if i:
        if i == 'control':
            changed = src.replace(b"Varnish",b"VARNISH",1)
        else:
            changed = src.replace(b'set beresp.ttl = 120s;', ('set beresp.ttl = %ds;'%(120+i)).encode(),1)
        assert changed != src
        item = tf.getmember(key)
        offset = item.offset_data
        assert len(changed)==len(src)
        data = data[:offset]+changed+data[offset+len(src):]
        src = changed
    log = Path(label+str(i)+'.build')
    with log.open('wb') as fd:
        subprocess.run(['docker','build','--progress=plain','-t',tag,'-f','dev.Dockerfile','-'],input=data,stdout=fd,stderr=fd,check=True)
    counts['builds'] += 1
    output = log.read_text()
    step = re.search(r'^(#\d+) \[.*?\] RUN .*install.sh',output,re.M).group(1)
    rerun = step+' CACHED' not in output
    counts['package_runs'] += int(rerun)
    image = json.loads(run('docker','image','inspect',tag))[0]
    history = json.loads(run('curl','-fsS','--unix-socket',socket,'http://localhost/v1.47/images/'+tag+'/history'))[::-1]
    sizes = [h['Size'] for h in history if h['Size'] or h['CreatedBy'].startswith('WORKDIR ')]
    ids = image['RootFS']['Layers']
    assert image['Size']==sum(sizes) and len(sizes)==len(ids), (sizes,ids)
    check = 'test "$(id -un)" = varnish && test -w /workspace && test -f /etc/varnish/secret && test -s /etc/ssl/certs/ca-certificates.crt && (for exe in bash curl git make openssl ps python3 shellcheck varnishd; do command -v "$exe" || exit 1; done) && sha256sum '+key+' && /start.sh --check'
    with open(label+str(i)+'.check','wb') as f:
        digest = run(*sandbox,tag,'bash','-ec',check,stderr=f)
    assert hashlib.sha256(src).hexdigest().encode() in digest
    counts['verified'] += 1
    if i==0:
        with open(label+'.gate','wb') as f:
            for cmd in [sandbox+[tag],['bash','repo/test/e2e/assert-varnish-version.sh',tag]]:
                subprocess.run(cmd,stdout=f,stderr=f,check=True)
        counts['gates'] += 1
    print(label,i,'image',sum(sizes),'package_run',rerun,flush=True)
    return list(zip(ids,sizes))
def main():
    versions = dict(arg.split('=',1) for arg in sys.argv[1:])
    initial = {label:measure(label,ref,0) for label,ref in versions.items()}
    samples = {label:[] for label in versions}
    for i in (['control',1] if os.getenv('CONTROL') else range(1,6)):
        for label,ref in versions.items():
            a,b = initial[label], measure(label,ref,i)
            shared=0
            for x,y in zip(a,b):
                if x!=y: break
                shared+=x[1]
            total=sum(size for _,size in a+b)-shared
            samples[label].append(total)
            counts['pairs']+=1
            print(label,i,'shared',shared,'added',sum(s for _,s in b)-shared,'pair',total,flush=True)
    for label,rows in samples.items():
        print(label,'n',len(rows),'median',statistics.median(rows),'min',min(rows),'max',max(rows))
try:
    main()
except BaseException:
    counts['errors'] += 1
    raise
finally:
    print(counts)
