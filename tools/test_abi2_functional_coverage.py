import unittest
from tools.abi2_functional_coverage import bins,parse,aggregate,NAMED_GROUP_RANGES

def log(ids):
    return ''.join(f'ABI2_FC_HIT id={i} count=1\n' for i in ids)+f'ABI2_FC_SUMMARY bins=129 hit={len(ids)} native={len(ids)*100/129:.6f}\n'

def named_log(ids):
    result=log(ids)
    for name,first,last in NAMED_GROUP_RANGES:
        total=last-first+1
        hit=len(set(ids)&set(range(first,last+1)))
        result+=f'ABI2_FC_GROUP name={name} bins={total} hit={hit} native={100*hit/total:.6f}\n'
    return result

class CoverageEvidenceTest(unittest.TestCase):
    def test_native_counter_reconciliation(self):
        self.assertEqual(len(parse(log([0,28,128]))['hits']),3)
    def test_legacy_named_groups_are_explicitly_unavailable(self):
        result=parse(log([0,28,128]))
        self.assertEqual(result['named_groups_status'],'legacy_not_reported')
        self.assertEqual(result['named_groups'],[])
    def test_named_native_groups_match_observed_ids(self):
        result=parse(named_log([0,23,24,63,71,106,128]))
        self.assertEqual(result['named_groups_status'],'native_verified')
        groups={g['name']:g for g in result['named_groups']}
        self.assertEqual(len(groups),14)
        self.assertEqual(groups['csr_write']['hit_ids'],[0,23])
        self.assertEqual(groups['reset_recovery']['hit_ids'],[71,106])
        self.assertEqual(groups['write_id_error']['native_covergroup_percent'],100)
        self.assertEqual(groups['start_decision']['hit'],0)
        self.assertEqual(sum(g['hit'] for g in groups.values()),7)
        self.assertEqual(sum(g['total'] for g in groups.values()),129)
    def test_missing_named_group_rejected(self):
        text=named_log([0])
        text='\n'.join(line for line in text.splitlines() if 'name=csr_read ' not in line)+'\n'
        with self.assertRaisesRegex(ValueError,'missing/unknown'):parse(text)
    def test_duplicate_named_group_rejected(self):
        text=named_log([0])
        text+=next(line+'\n' for line in text.splitlines() if 'name=csr_read ' in line)
        with self.assertRaisesRegex(ValueError,'duplicate named'):parse(text)
    def test_unknown_named_group_rejected(self):
        with self.assertRaisesRegex(ValueError,'missing/unknown'):
            parse(named_log([0]).replace('name=csr_read ','name=unknown '))
    def test_named_group_denominator_mismatch_rejected(self):
        with self.assertRaisesRegex(ValueError,'counters disagree'):
            parse(named_log([0]).replace('name=csr_write bins=24','name=csr_write bins=25'))
    def test_named_group_hit_mismatch_rejected(self):
        with self.assertRaisesRegex(ValueError,'counters disagree'):
            parse(named_log([0]).replace('name=csr_write bins=24 hit=1','name=csr_write bins=24 hit=2'))
    def test_named_group_native_mismatch_rejected(self):
        with self.assertRaisesRegex(ValueError,'counters disagree'):
            parse(named_log([0]).replace('name=csr_read bins=4 hit=0 native=0.000000',
                                         'name=csr_read bins=4 hit=0 native=25.000000'))
    def test_malformed_named_group_is_not_treated_as_legacy(self):
        for malformed in ('ABI2_FC_GROUP name=csr_write native=NaN',
                          'ABI2_FC_GROUP name=csr_write bins=24 hit=1 native=4.166667 trailing',
                          'ABI2_FC_GROUP'):
            with self.subTest(malformed=malformed),self.assertRaisesRegex(ValueError,'malformed'):
                parse(log([0])+malformed+'\n')
    def test_missing_summary(self):
        with self.assertRaises(ValueError):parse('ABI2_FC_HIT id=1 count=5\n')
    def test_duplicate_bin(self):
        with self.assertRaises(ValueError):parse(log([1,1]))
    def test_out_of_range(self):
        with self.assertRaises(ValueError):parse(log([129]))
    def test_wrong_native(self):
        with self.assertRaises(ValueError):parse(log([1]).replace('0.775194','100.000000'))
    def test_failed_run_never_contributes(self):
        r=aggregate([dict(case='bad',passed=False,functional_coverage=parse(named_log([1])))])
        self.assertEqual(r['hit'],0)
        self.assertTrue(all(g['hit']==0 for g in r['named_groups']))
        self.assertEqual(r['named_group_run_evidence'],dict(native_verified=0,legacy_not_reported=0))
    def test_merge_is_union_not_sum_of_percentages(self):
        r=aggregate([dict(case=n,passed=True,functional_coverage=parse(log(ids))) for n,ids in [('a',[0,1]),('b',[1,2])]])
        self.assertEqual(r['hit'],3);self.assertEqual(r['bins'][1]['count'],2)
        self.assertEqual(r['bins'][1]['witnesses'],['a','b'])
    def test_named_group_merge_uses_bin_union_and_keeps_seed_witnesses(self):
        runs=[dict(case='same_case',seed=seed,passed=True,functional_coverage=parse(named_log(ids)))
              for seed,ids in [(7,[0,1]),(19,[1,2])]]
        result=aggregate(runs)
        csr=next(g for g in result['named_groups'] if g['name']=='csr_write')
        self.assertEqual(csr['hit'],3)
        self.assertEqual(csr['percent'],12.5)
        self.assertEqual(csr['hit_ids'],[0,1,2])
        self.assertEqual(result['bins'][1]['witnesses'],['same_case@seed=7','same_case@seed=19'])
        self.assertEqual(result['named_group_run_evidence'],dict(native_verified=2,legacy_not_reported=0))
        self.assertNotIn('native_covergroup_percent',csr)
    def test_legacy_and_named_runs_merge_with_visible_provenance(self):
        old_coverage=parse(log([0]))
        # Reports saved before named groups have neither of these new fields.
        del old_coverage['named_groups_status'];del old_coverage['named_groups']
        result=aggregate([dict(case='old',passed=True,functional_coverage=old_coverage),
                          dict(case='new',passed=True,functional_coverage=parse(named_log([1])))])
        self.assertEqual(result['named_groups'][0]['hit_ids'],[0,1])
        self.assertEqual(result['named_group_run_evidence'],dict(native_verified=1,legacy_not_reported=1))
    def test_stable_schema(self):
        b=bins()
        self.assertEqual([r['id'] for r in b],list(range(129)))
        self.assertEqual(len(set((r['group'],r['name']) for r in b)),129)
        self.assertEqual(b[64]['name'],'ar.next_success')
        self.assertEqual(b[107]['name'],'normal.reuse')
        self.assertEqual(b[128]['name'],'reset.B.wait_2_to_31.next_success')
        self.assertEqual([i for _,first,last in NAMED_GROUP_RANGES for i in range(first,last+1)],list(range(129)))

if __name__=='__main__':unittest.main()
