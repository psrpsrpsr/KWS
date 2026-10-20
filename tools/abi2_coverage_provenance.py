"""Validate the executed seed and observed random policy, independently of manifests."""
import re

def validate_seed(command, seed, log, require_bp=False):
    values=[command[i+1] for i,x in enumerate(command[:-1]) if x=='--sv_seed']
    if values!=[str(seed)]:raise ValueError('simulation seed differs from declared seed')
    plus=[command[i+1].strip('"') for i,x in enumerate(command[:-1]) if x=='--testplusarg']
    def argument(name):
        matches=[x.split('=',1)[1] for x in plus if x.startswith(name+'=')]
        if len(matches)!=1:raise ValueError('missing/duplicate '+name)
        return matches[0]
    if require_bp:
        expected=(argument('BP_PROFILE'),str(seed),argument('BP_MASK'))
        if argument('BP_SEED')!=str(seed):raise ValueError('random stream seed differs from simulation seed')
        observed=re.findall(r'^ABI2_BP_CONFIG profile=(\w+) seed=(\d+) mask=(\d+) max=31$',log,re.M)
        if observed!=[expected]:raise ValueError('observed random policy differs from executed command')

