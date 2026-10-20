"""Selected fixed-FE deployment overlay; preserves historical v0.1 evidence."""
from tools.kws_fe_contract import preflight as historical_preflight

CHECKPOINT_SHA256='815afd99d834c040abd3ab9bd28f92502f63da058a11bd01aa5f896927febca2'
INPUT_SCALE=0.1087835505604744
MULTIPLIER=1233805362
SHIFT=47

def preflight(program,**job):
    """Fixed selected profile + D05 exclusive-end, before any DMA launch."""
    result=historical_preflight(program,**job)
    if (job['multiplier'],job['shift'])!=(MULTIPLIER,SHIFT):
        raise ValueError('selected fixed-FE profile requires its bound M/S')
    for address,length in ((job['pcm_addr'],32000),(job['feature_addr'],4040)):
        if address+length>(1<<64)-1:
            raise ValueError('D05: exclusive end must be representable in 64 bits')
    return result
