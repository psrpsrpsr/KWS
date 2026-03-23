labels = ['_silence_','_unknown_','down','go','left','no','off','on','right','stop','up','yes']
true_labels = ['yes','no','go','stop','up','down','left','right','on','off']
true_indices = [11, 5, 3, 9, 10, 2, 4, 8, 7, 6]

# Verilog argmax from simulation
verilog_argmax = [2, 3, 2, 2, 3, 3, 2, 3, 3, 3]

# Python argmax (all correct from gen_multi_audio_test.py)
python_argmax = [11, 5, 3, 9, 10, 2, 4, 8, 7, 6]

print(f"{'Sample':>8} | {'True':>8} | {'Python':>8} | {'Verilog':>8} | Py OK | V OK")
print("-" * 65)
py_correct = 0; v_correct = 0
for i in range(10):
    py_pred = labels[python_argmax[i]]
    v_pred = labels[verilog_argmax[i]]
    py_ok = python_argmax[i] == true_indices[i]
    v_ok = verilog_argmax[i] == true_indices[i]
    py_correct += int(py_ok)
    v_correct += int(v_ok)
    mark_py = "Y" if py_ok else "N"
    mark_v = "Y" if v_ok else "N"
    print(f"{true_labels[i]:>8} | {true_labels[i]:>8} | {py_pred:>8} | {v_pred:>8} |   {mark_py}   |   {mark_v}")

print(f"\nPython accuracy:  {py_correct}/10 ({py_correct*10}%)")
print(f"Verilog accuracy: {v_correct}/10 ({v_correct*10}%)")
print(f"\nVerilog predictions: {[labels[x] for x in verilog_argmax]}")
print(f"Verilog only predicts: {set([labels[x] for x in verilog_argmax])}")
