"""Usage: python run_integer.py --input golden_io.npz --output logits.npy"""
import argparse
from pathlib import Path
import numpy as np
import torch
from integer_reference import IntegerNetwork


def main():
    parser=argparse.ArgumentParser()
    parser.add_argument('--input',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    args=parser.parse_args()
    array=np.load(args.input,allow_pickle=False)
    if isinstance(array,np.lib.npyio.NpzFile):array=array['input_int8']
    if array.dtype!=np.int8:raise TypeError('Expected INT8 input features, shape [N,1,40,T]')
    torch.set_num_threads(4)
    network=IntegerNetwork(Path(__file__).parent)
    logits=network(torch.from_numpy(array.copy())).numpy()
    np.save(args.output,logits)
    print('Saved INT32 logits (real scale 2^-20):',args.output)


if __name__=='__main__':main()
