import unittest
from tools.kws_fe_contract import canonical_program
from tools.kws_fe_deployment import preflight,MULTIPLIER,SHIFT

class DeploymentTests(unittest.TestCase):
    def setUp(self):
        self.program=b''.join(d.encode() for d in canonical_program())
        self.job=dict(pcm_addr=0x100000,feature_addr=0x200000,multiplier=MULTIPLIER,shift=SHIFT)
    def test_ordinary(self):
        self.assertEqual(preflight(self.program,**self.job)['feature_beats'],505)
    def test_exclusive_end(self):
        for key,length in [('pcm_addr',32000),('feature_addr',4040)]:
            with self.assertRaisesRegex(ValueError,'D05'):
                preflight(self.program,**{**self.job,key:(1<<64)-length})
            self.assertEqual(preflight(self.program,**{**self.job,key:(1<<64)-length-8})['last_keep'],255)
    def test_profile_binding(self):
        for name in ('multiplier','shift'):
            with self.assertRaisesRegex(ValueError,'bound'):
                preflight(self.program,**{**self.job,name:self.job[name]-1})
    def test_adjacent_and_overlap(self):
        preflight(self.program,**{**self.job,'feature_addr':self.job['pcm_addr']+32000})
        with self.assertRaises(ValueError):
            preflight(self.program,**{**self.job,'feature_addr':self.job['pcm_addr']+31992})

if __name__=='__main__': unittest.main()
