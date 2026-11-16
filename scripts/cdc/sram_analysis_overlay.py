"""Restricted SpyGlass compatibility overlay; never use as production SRAM RTL."""
import hashlib
import re

SOURCE = 'soc/pulp_npu_v2/rtl/tech_cells_generic/src/rtl/tc_sram.sv'
EXPECTED = 'e815e5d70aa530f8bcd99dd68c8791c7f8b46295e5fdfd75651eb2807f79abe9'


def overlay(raw):
    if hashlib.sha256(raw).hexdigest() != EXPECTED:
        raise ValueError('tc_sram changed: review and revalidate the analysis overlay')
    text = raw.decode('utf-8')
    pattern = r'  function automatic data_t random_init_word\(\);.*?  endfunction'
    replacement = '''  // Analysis only: deployed L2 uses SimInit="none".
  // Fail elaboration for any other initialization contract.
  if (SimInit != "none") begin : gen_unsupported_analysis_init
    CDC_ANALYSIS_REQUIRES_SIMINIT_NONE unsupported_configuration();
  end
  function automatic data_t random_init_word();
    random_init_word = 'x;
  endfunction'''
    result, count = re.subn(pattern, replacement, text, flags=re.S)
    if count != 1:
        raise ValueError('expected exactly one initialization helper')
    return result
