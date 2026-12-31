"""Validate exact scope before attaching results. A native Mac is not an iPhone."""
import argparse,json,platform,subprocess
from pathlib import Path
BASE='cfa3fc10336332c81ca4975099cb34dc234d1d0f'
def attest(raw, expected, probe, meta):
    def check(ok, name):
        if not ok: raise ValueError(name)
    check(meta['system']=='Darwin' and meta['machine']=='arm64','not Darwin arm64')
    check(raw['arms']['baseline']['commit']==BASE and raw['arms']['candidate']['commit']==expected,'wrong revisions')
    check(all(not arm['working_tree_dirty'] for arm in raw['arms'].values()),'dirty source')
    check(raw['pairs']==8 and raw['workers_limit']==4 and raw['groups']==16,'wrong workload allocation')
    check(raw['logical_bytes']==137367259 and len(raw['trials'])==16,'wrong logical data or trials')
    for i in range(8):
        rows=raw['trials'][i*2:(i+1)*2]
        check([r['pair'] for r in rows]==[i+1,i+1],'wrong pair')
        check([r['arm'] for r in rows]==(['baseline','candidate'] if i%2==0 else ['candidate','baseline']),'wrong order')
        for r in rows:
            v=r['verified'];check(v['regular_members']==70 and v['verified_logical_bytes']==137367259,'incomplete byte verification')
    check(probe.get('selected_in_probe') in ('armv8-ieee','sdk-libz'),'unknown CRC path')
    check(probe['selected_in_probe']!='armv8-ieee' or probe['compiled_arm_crc_candidate'],'invalid ARM claim')
    def mark_no_procfs(node):
        if isinstance(node,dict):
            for key,val in node.items():
                if key in ('process_read_chars','process_write_chars','cold_import_read_chars','cold_import_write_chars'): node[key]=None
                else: mark_no_procfs(val)
        elif isinstance(node,list):
            for item in node:mark_no_procfs(item)
    mark_no_procfs(raw)
    raw['apple_host_metadata']=meta;raw['additional_crc_process']=probe
    raw['scope']='Native macOS arm64 host, not iOS or A19 Pro. APFS st_blocks are sampled and can count shared extents; no disk-exclusive claim. No Linux /proc IO counters (null). Only local archive data pipeline; no signing, network, system installation or background grants. CRC probe selection applies only to its own process.'
    return raw
def cmd(*args):return subprocess.check_output(args,text=True).strip()
def fs_kind(path):
    import plistlib
    device=cmd('df','-P',str(path)).splitlines()[-1].split()[0]
    if not device.startswith('/dev/'):return 'unknown (non-local df source)'
    try:
        blob=subprocess.check_output(['diskutil','info','-plist',device])
        return str(plistlib.loads(blob).get('FilesystemType','unknown'))
    except (OSError,ValueError,subprocess.SubprocessError):return 'unknown'

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('raw',type=Path);p.add_argument('probe',type=Path);p.add_argument('expected');p.add_argument('out',type=Path);a=p.parse_args()
    a.out.write_text(json.dumps(attest(json.loads(a.raw.read_text()),a.expected,json.loads(a.probe.read_text()),{
        'machine':platform.machine(),'system':platform.system(),'macos':cmd('sw_vers','-productVersion'),'cpu':cmd('sysctl','-n','machdep.cpu.brand_string'),
        'logical_cores':int(cmd('sysctl','-n','hw.logicalcpu')),'compiler':cmd('xcrun','clang','--version').splitlines()[0],
        'xcode':cmd('xcodebuild','-version'), 'filesystem':fs_kind(a.raw.parent)
    }),indent=1)+'\n')
