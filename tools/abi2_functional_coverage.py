"""Versioned explicit functional projections; never a total-design coverage claim."""
import re

SCHEMA='abi2-functional-v1'

# Native named groups partition the existing requirements; they do not add a
# second set of obligations or change the stable 129-bin denominator.
NAMED_GROUP_RANGES=(
    ('csr_write',0,23),
    ('csr_read',24,27),
    ('start_decision',28,30),
    ('terminal_result',31,36),
    ('dma_boundary',37,44),
    ('read_response_error',45,50),
    ('read_id_error',51,53),
    ('read_last_error',54,56),
    ('write_response_error',57,62),
    ('write_id_error',63,63),
    ('abort_recovery',64,70),
    ('reset_recovery',71,106),
    ('reload_generations',107,118),
    ('backpressure_recovery',119,128),
)


def named_group_union(hit_ids):
    """Describe named groups from stable bin IDs, never average percentages."""
    hit_ids=set(hit_ids)
    groups=[]
    for name,first,last in NAMED_GROUP_RANGES:
        present=[i for i in range(first,last+1) if i in hit_ids]
        groups.append(dict(name=name,first_id=first,last_id=last,total=last-first+1,
                           hit=len(present),percent=100*len(present)/(last-first+1),
                           hit_ids=present,
                           missing_ids=[i for i in range(first,last+1) if i not in hit_ids]))
    return groups


def parse_named_groups(log,hit_ids):
    lines=re.findall(r'^ABI2_FC_GROUP\b[^\r\n]*',log,re.M)
    if not lines:
        return 'legacy_not_reported',[]
    reported={}
    pattern=r'ABI2_FC_GROUP name=(\w+) bins=(\d+) hit=(\d+) native=(\d+(?:\.\d+)?)'
    for line in lines:
        match=re.fullmatch(pattern,line)
        if not match:
            raise ValueError('malformed named functional group summary')
        name,total,hit,native=match.groups()
        if name in reported:
            raise ValueError('duplicate named functional group summary')
        reported[name]=(int(total),int(hit),float(native))
    if set(reported)!={name for name,_,_ in NAMED_GROUP_RANGES}:
        raise ValueError('missing/unknown named functional group summary')
    groups=named_group_union(hit_ids)
    for group in groups:
        total,hit,native=reported[group['name']]
        if (total!=group['total'] or hit!=group['hit'] or
                abs(native-group['percent'])>0.00001):
            raise ValueError('named native covergroup/custom event counters disagree: '+group['name'])
        group['native_covergroup_percent']=native
    return 'native_verified',groups

def bins():
    rows=[]
    def add(group,name): rows.append(dict(id=len(rows),group=group,name=name))
    for cat in ('rw','ro','unmapped','unaligned','zero_strobe','sparse_strobe','descriptor','portal'):
        for order in ('aw_first','w_first','same_cycle'): add('csr',f'write.{cat}.{order}')
    for cat in ('rw','ro','unmapped','unaligned'): add('csr',f'read.{cat}')
    for name in ('accepted_idle','rejected_idle','rejected_busy'): add('start',name)
    for result in ('success','error','aborted'):
        for overlap in (False,True): add('terminal',f'{result}.overlapping_start_{str(overlap).lower()}')
    for direction in ('input','output'):
        for split in (False,True):
            for pos in ('first','last'): add('dma',f'{direction}.split_{str(split).lower()}.{pos}')
    for resp in (2,3):
        for beat in ('first','middle','last'): add('error',f'rresp_{resp}.{beat}')
    for beat in ('first','middle','last'): add('error',f'wrong_rid.{beat}')
    for name in ('early_rlast.first','early_rlast.middle','missing_rlast.last'): add('error',name)
    for resp in (2,3):
        for pos in ('aligned','first_split','last_split'): add('error',f'bresp_{resp}.{pos}')
    add('error','wrong_bid')
    for phase in ('ar','read','compute','aw','w','b','completion'): add('abort_recovery',phase+'.next_success')
    for kind in ('hard','flush'):
        for phase in ('ar','read','compute','aw','w','b','descriptor','parameter','configuration'):
            for reuse in (False,True): add('reset_recovery',f'{kind}.{phase}.epoch_id_reuse_{str(reuse).lower()}.next_success')
    for context in ('normal','after_hard','after_flush'):
        for relation in ('reuse','program_changed','model_changed','both_changed'):
            add('reload',context+'.'+relation)
    for action in ('abort','reset'):
        for channel in ('AR','R','AW','W','B'): add('backpressure_recovery',action+'.'+channel+'.wait_2_to_31.next_success')
    assert len(rows)==129
    return rows

def parse(log):
    rows=[tuple(map(int,m)) for m in re.findall(r'^ABI2_FC_HIT id=(\d+) count=(\d+)$',log,re.M)]
    summary=re.findall(r'^ABI2_FC_SUMMARY bins=(\d+) hit=(\d+) native=([0-9.]+)$',log,re.M)
    if len(summary)!=1 or int(summary[0][0])!=129: raise ValueError('missing/duplicate functional summary')
    if len({i for i,n in rows})!=len(rows) or any(not 0<=i<129 or n<=0 for i,n in rows):
        raise ValueError('invalid/duplicate bin')
    native=float(summary[0][2])
    if int(summary[0][1])!=len(rows) or abs(native-len(rows)*100/129)>0.00001:
        raise ValueError('native covergroup/custom event counters disagree')
    group_status,groups=parse_named_groups(log,[i for i,n in rows])
    return dict(schema=SCHEMA,hits=[dict(id=i,count=n) for i,n in rows],native_covergroup_percent=native,
                named_groups_status=group_status,named_groups=groups)

def aggregate(runs):
    counts=[0]*129; witnesses=[[] for _ in counts]
    group_evidence=dict(native_verified=0,legacy_not_reported=0)
    for run in runs:
        if not run['passed']: continue
        status=run['functional_coverage'].get('named_groups_status','legacy_not_reported')
        group_evidence[status]+=1
        for row in run['functional_coverage']['hits']:
            counts[row['id']]+=row['count'];witnesses[row['id']].append(run['case']+(f"@seed={run['seed']}" if 'seed' in run else ''))
    rows=[dict(**b,count=counts[b['id']],witnesses=witnesses[b['id']]) for b in bins()]
    return dict(schema=SCHEMA,scope='129 explicit plan projections, not complete NPU/KWS coverage',
                hit=sum(n>0 for n in counts),total=129,bins=rows,
                named_groups=named_group_union(i for i,n in enumerate(counts) if n),
                named_group_aggregation='Stable-bin union, not percentage averaging or a native merged database',
                named_group_run_evidence=group_evidence,
                missing=[r for r in rows if not r['count']],
                exclusions='None waived. Unhit projections remain open pending reachability review.')
