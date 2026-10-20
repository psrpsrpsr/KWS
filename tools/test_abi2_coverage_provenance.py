import unittest
from tools.abi2_coverage_provenance import validate_seed

def command(seed=23):
    return ['xsim','snapshot','--sv_seed',str(seed),'--testplusarg','"BP_PROFILE=mixed"',
            '--testplusarg',f'"BP_SEED={seed}"','--testplusarg','"BP_MASK=31"']
LOG='ABI2_BP_CONFIG profile=mixed seed=23 mask=31 max=31\n'

class CoverageProvenanceTest(unittest.TestCase):
    def test_actual_random_policy(self):validate_seed(command(),23,LOG,True)
    def test_deterministic_case_seed(self):validate_seed(command(),23,'',False)
    def test_command_seed_mismatch(self):
        with self.assertRaises(ValueError):validate_seed(command(),24,LOG,True)
    def test_duplicate_sim_seed(self):
        with self.assertRaises(ValueError):validate_seed(command()+['--sv_seed','23'],23,LOG,True)
    def test_observed_seed_mismatch(self):
        with self.assertRaises(ValueError):validate_seed(command(),23,LOG.replace('seed=23','seed=1'),True)
    def test_profile_mismatch(self):
        with self.assertRaises(ValueError):validate_seed(command(),23,LOG.replace('mixed','long'),True)
    def test_missing_observed_configuration(self):
        with self.assertRaises(ValueError):validate_seed(command(),23,'',True)
    def test_duplicate_configuration(self):
        with self.assertRaises(ValueError):validate_seed(command(),23,LOG+LOG,True)

