"""Current-source functional plan projections and native statement/branch collection."""
import sys
import re
import run_abi2_uvm_exception as regression
from run_abi2_uvm_w3 import job_evidence
from run_abi2_uvm_configreset import evidence as configreset_evidence
from run_abi2_uvm_backpressure import observed_evidence,job_evidence as bp_jobs,recovery_evidence
from run_abi2_uvm_resetmatrix import evidence as reset_evidence

def required_hit(log,bin_id):
    return re.search(rf'^ABI2_FC_HIT id={bin_id} count=[1-9][0-9]*$',log,re.M) is not None

def generation_transition_evidence(log,kind,relation):
    # Exactly two jobs: the initial job establishes the generation baseline;
    # only the second accepted job may sample a generation transition.
    target=107+4*('none','hard','flush').index(kind)+relation
    return (re.findall(rf'^ABI2_FC_HIT id={target} count=(\d+)$',log,re.M)==['1'] and
            not any(required_hit(log,b) for b in range(107,119) if b!=target))

def coverage_reset_evidence(log,kind,phase,reuse):
    marker=f'ABI2_COVERAGE_RESET kind={kind} phase={phase} reuse={reuse} accepted=2 cancelled=1 matched=1 pending=0'
    if log.count(marker)!=1:return False
    target=71+18*int(kind=='flush')+2*('ar','read','compute','aw','w','b','descriptor','parameter').index(phase)+reuse
    if not required_hit(log,target):return False
    if phase not in ('descriptor','parameter'):return reset_evidence(log,kind+'_'+phase)
    cancel=re.findall(r'ABI2_RESET_MATRIX_CANCEL kind=(\w+) phase=(\w+) cancelled=1 R=(\d+) W=(\d+) AR=(\d+) AW=(\d+) B=0 pending=0',log)
    if len(cancel)!=1 or cancel[0][:2]!=(kind,phase):return False
    r,w,ar,aw=map(int,cancel[0][2:])
    pub=2 if kind=='hard' else 1
    return r==w==aw==0 and ar in (0,1) and log.count(f'ABI2_RESET_MATRIX_RECOVERY kind={kind} phase={phase} accepted=2 cancelled=1 successful=1 matched=1 publishes={pub} commits={pub} R=505 W=2 B=2 pending=0')==1

def bp_evidence(log,case=None):
    try:stats=observed_evidence(log)
    except ValueError:return False
    return recovery_evidence(log,case,stats) if case else bp_jobs(log)

regression.register('coverage_csr','coverage','w3','abi2_uvm_coverage_csr_test',2,[],lambda log:job_evidence(log,2))
regression.register('coverage_pair','coverage','w3','abi2_uvm_w3_test',2,[],lambda log:job_evidence(log,2))
regression.register('coverage_abort_b','coverage','coveragebabort','abi2_uvm_coverage_b_abort_test',2,
    ['ABI2_WRITE_ABORT=split'],lambda log:
        log.count('ABI2_COVERAGE_B_ABORT B=0 W=1 core_done=0 ABORT=OKAY pending=1')==1 and
        log.count('ABI2_WRITE_ABORT_RECOVERY mode=split accepted=2 aborted=1 successful=1 matched=2 R=1010 W=3 B=3 publishes=1 commits=1')==1)
regression.register('coverage_early_first','coverage','lastmatrix','abi2_uvm_coverage_early_test',2,
    ['LAST_KIND=early','LAST_POSITION=first'],lambda log:
        log.count('ABI2_LAST_MATRIX_RELEASE kind=early position=first R=1 busy=0 terminal=1')==1 and
        log.count('ABI2_LAST_MATRIX_RECOVERY kind=early position=first accepted=2 failed=1 successful=1 matched=2 input_beats=506 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1')==1)
for case in ('pre','post','visible','metadata'):
    regression.register('configreset_'+case,'configreset','configreset','abi2_uvm_configreset_test',1,
                        ['CONFIG_RESET_CASE='+case],lambda log,case=case:configreset_evidence(log,case))
for kind in ('hard','flush'):
    for reuse in (0,1):
        regression.register(f'covconfig_{kind}_{reuse}','coverage_config','coverageconfig','abi2_uvm_coverage_config_test',2,
            [f'RESET_KIND={kind}',f'COVERAGE_REUSE_ID={reuse}'],lambda log,k=kind,r=reuse:
                log.count(f'ABI2_COVERAGE_CONFIG_ASSERT kind={k} commit_pending=1 matched=1 BVALID=0')==1 and
                log.count(f'ABI2_COVERAGE_CONFIG kind={k} reuse={r} accepted=2 matched=2 resets=1 config_cancelled=1 job_cancelled=0 pending=0')==1 and
                required_hit(log,87+18*int(k=='flush')+r))
    for phase in ('ar','read','compute','aw','w','b','descriptor','parameter'):
        for reuse in (0,1):
            regression.register(f'covreset_{kind}_{phase}_{reuse}','coverage_reset','resetmatrix','abi2_uvm_coverage_reset_test',2,
                [f'RESET_KIND={kind}',f'RESET_PHASE={phase}',f'COVERAGE_REUSE_ID={reuse}'],
                lambda log,k=kind,p=phase,r=reuse:coverage_reset_evidence(log,k,p,r))
for beat in (0,7):
    for overlap in (0,1):
        regression.register(f'covrid_{beat}_{overlap}','coverage_rid','coveragerid','abi2_uvm_coverage_rid_test',2,
            [f'COVERAGE_RID_BEAT={beat}',f'COVERAGE_OVERLAP={overlap}'],lambda log,b=beat,o=overlap:
                log.count(f'ABI2_COVERAGE_RID_RESULT beat={b} accepted=1 R={b+1} W=0 error=05 terminal=1 owner_retained=1')==1 and
                log.count(f'ABI2_COVERAGE_RID_DRAIN beat={b} R=16 matching_last=1 busy=0 terminal=1')==1 and
                log.count('ABI2_COVERAGE_RID_RECOVERY accepted=2 failed=1 successful=1 matched=2 input_beats=521 output_beats=2 b=2 publishes=1 commits=1 same_job_id=1')==1 and
                log.count('ABI2_COVERAGE_RID_OVERLAP accepted=1 START=SLVERR terminal=0')==o and required_hit(log,51+int(b!=0)))
for profile in ('zero','short','medium','long','edge','mixed'):
    regression.register('covbp_'+profile,'coverage_random','bp','abi2_uvm_bp_test',2,
        ['COVERAGE_BP_NORMAL',f'BP_PROFILE={profile}','BP_MASK=31'],bp_evidence)
for kind in ('none','hard','flush'):
    for relation in range(4):
        for reuse in ((0,1) if kind!='none' and relation==0 else (1,)):
            regression.register(f'covreload_{kind}_{relation}_{reuse}','coverage_reload','coveragereload','abi2_uvm_coverage_reload_test',2,
                [f'RESET_KIND={kind}',f'COVERAGE_RELATION={relation}',f'COVERAGE_REUSE_ID={reuse}'],
                lambda log,k=kind,r=relation,u=reuse:
                    log.count(f'ABI2_COVERAGE_RELOAD kind={k} relation={r} reuse={u} accepted=2 matched=2 resets={int(k!="none")} cancelled=0 pending=0')==1 and
                    generation_transition_evidence(log,k,r) and
                    not any(required_hit(log,b) for b in range(71,107)))
for case in ('flush_read','flush_w','flush_b','abort_read','abort_w'):
    suite='resetmatrix' if case.startswith('flush') else 'computeabort' if case=='abort_read' else 'writeabort'
    test='abi2_uvm_bp_flush_test' if suite=='resetmatrix' else 'abi2_uvm_bp_read_abort_test' if suite=='computeabort' else 'abi2_uvm_bp_write_abort_test'
    regression.register('covbp_'+case,'coverage_bp_recovery',suite,test,2,
        ['BP_PROFILE=long','BP_MASK=31','RESET_KIND=flush','RESET_PHASE='+case.split('_')[1],'ABI2_ABORT_PHASE=read','ABI2_WRITE_ABORT=w'],
        lambda log,c=case:bp_evidence(log,c))
if __name__=='__main__':
    if '--coverage' not in sys.argv: sys.argv.append('--coverage')
    raise SystemExit(regression.main())
