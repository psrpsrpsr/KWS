# Generated ABI 2 bindings

Do not edit the language bindings in this directory by hand.  They are emitted
from `spec/abi2/kws_npu_abi2.json` by:

```powershell
python tools/abi2/gen_abi2.py
```

Use `python tools/abi2/gen_abi2.py --check` to detect schema/binding drift and
`python tools/abi2/test_abi2.py` for round-trip and layout tests.

The generated Python module also contains normative output-math version 1
scalar helpers/KATs.  The C and SystemVerilog bindings publish the matching
contract version, numeric limits, and signed-RNE KAT constants.
