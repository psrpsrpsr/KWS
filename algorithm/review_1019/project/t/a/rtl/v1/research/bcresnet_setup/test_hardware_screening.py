"""Independent packing and geometry cases, plus candidate invariants."""
import unittest
import torch
from torch import nn
from screen_hardware_candidates import analyze,valid_taps,abi,make_causal,build


class HardwareScreeningTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        torch.set_num_threads(1)
        cls.base=analyze(dict(name='base'))

    def test_weight_bank_boundary_addresses(self):
        # KAT values independent of the screening formula.
        for address,expected in [(0,(0,0,0)),(3,(0,0,3)),(4,(0,1,0)),
                                 (15,(0,3,3)),(16,(1,0,0)),(8191,(511,3,3))]:
            self.assertEqual(abi.weight_physical_location(address),expected)
        addresses=range(12,12+24)
        self.assertEqual({abi.weight_physical_location(a)[0] for a in addresses},{0,1,2})

    def test_causal_skip_padding_geometry(self):
        conv=nn.Conv2d(3,9,3,padding=1,bias=False)
        make_causal(conv)
        # Height tap totals:2+3+3+3+2=13; causal width:1+2+3+3+3=12.
        self.assertEqual(valid_taps(conv,(1,3,5,5),(1,9,5,5)),156)
        self.assertEqual(156*3*2,936) # TB dense gather rule: Cin * ceil(Cout/8)

    def test_noncausal_symmetric_padding_geometry(self):
        conv=nn.Conv2d(3,9,3,padding=1,bias=False)
        # Independently counted valid taps on both axes: 2+3+3+3+2=13.
        self.assertEqual(valid_taps(conv,(1,3,5,5),(1,9,5,5)),169)
        dilated=nn.Conv2d(3,9,(1,3),padding=(0,2),dilation=(1,2),bias=False)
        # At five time positions: 2,2,3,2,2 valid taps.
        self.assertEqual(valid_taps(dilated,(1,3,1,5),(1,9,1,5)),11)

    def test_exporter_baseline_and_bn_savings(self):
        b=self.base
        self.assertEqual((b['conv_kernel_elements'],b['weight_logical_allocated_bytes'],b['descriptor_count']),(6804,6864,69))
        bn=analyze(dict(name='bn',bn_stages=[0,1,2,3]))
        self.assertEqual(b['trainable_params']-bn['trainable_params'],1472)
        self.assertEqual(b['parameter_allocated_records']-bn['parameter_allocated_records'],736)
        self.assertEqual(b['memory']['parameter_runtime_record_reads'],bn['memory']['parameter_runtime_record_reads'])
        self.assertEqual(b['memory']['parameter_preflight_record_reads']-bn['memory']['parameter_preflight_record_reads'],736)

    def test_equal_width_transition_keeps_downsampling(self):
        model,_=build(dict(widths=[8,8,16,16]))
        self.assertTrue(model.BCBlocks[1][0].transition_block)
        self.assertTrue(model.BCBlocks[3][0].transition_block)
        with torch.no_grad():self.assertEqual(tuple(model(torch.zeros(1,1,40,101)).shape),(1,12))

    def test_capacity_rejections(self):
        up=analyze(dict(name='up',widths=[8,16,16,24]))
        self.assertTrue(any('Weight SRAM' in e for e in up['mapping_errors']))
        self.assertTrue(any('F1 bank' in e for e in up['mapping_errors']))
        group=analyze(dict(name='group',per_group=4,group_scope='all'))
        self.assertTrue(any('K=100' in e for e in group['mapping_errors']))
        self.assertFalse(group['deployment_supported'])


if __name__=='__main__':unittest.main()
