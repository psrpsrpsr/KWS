"""Standalone scientific figures for software fair-comparison R2."""
from pathlib import Path
import argparse,json
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt


def main(source,output):
    output.mkdir(parents=True,exist_ok=False)
    result=json.loads(source.read_text())
    groups=result['summary'];conditions=[n for n in groups if n!='all']
    policies=[f'{s}: {h*10}ms' for s in ('freeze','reset','template') for h in (0,20,50,100)]
    fig,axes=plt.subplots(2,2,figsize=(14,10),layout='constrained')
    for row,branch in enumerate(('oracle_clip','fe_relative')):
        miss=[];wrong=[]
        for state in ('freeze','reset','template'):
            for hold in (0,20,50,100):
                mr=[];wr=[]
                for c in conditions:
                    m=groups[c][f'{branch}_hold{hold}_{state}'];base=groups[c]['baseline']
                    mr.append(sum(m[w]['baseline_detected_lost'] for w in ('a','b')))
                    wr.append(sum(m[w]['wrong_keyword_events']-base[w]['wrong_keyword_events'] for w in ('a','b')))
                miss.append(mr);wrong.append(wr)
        for col,(data,title,cmap) in enumerate([(miss,'New A+B misses versus baseline','Reds'),(wrong,'A+B wrong-event count minus baseline','coolwarm')]):
            ax=axes[row,col];arr=np.array(data)
            lim=max(1,float(abs(arr).max()))
            im=ax.imshow(arr,aspect='auto',cmap=cmap,vmin=(0 if col==0 else -lim),vmax=lim)
            ax.set(xticks=range(len(conditions)),xticklabels=conditions,yticks=range(len(policies)),yticklabels=policies,
                   title=branch+'\n'+title)
            ax.tick_params(axis='x',rotation=22,labelsize=8);ax.tick_params(axis='y',labelsize=8)
            for i in range(arr.shape[0]):
                for j in range(arr.shape[1]):
                    ax.text(j,i,str(arr[i,j]),ha='center',va='center',fontsize=8,
                            color='white' if abs(arr[i,j])>.6*lim else 'black')
            fig.colorbar(im,ax=ax,shrink=.7)
    fig.suptitle('Frozen VB31 / normal-SNR controlled streams\nOracle is a labelled clip boundary; FE-relative assumes a quiet startup. Events are research-only.')
    fig.savefig(output/'quality_matrix.png',dpi=170);plt.close(fig)
    fig,axes=plt.subplots(1,2,figsize=(12,5),layout='constrained')
    colors=dict(freeze='#cc5533',reset='#4477aa',template='#228866')
    for ax,branch in zip(axes,('oracle_clip','fe_relative')):
        upper=1
        for state in ('freeze','reset','template'):
            x=[];y=[]
            for hold in (0,20,50,100):
                m=groups['all'][f'{branch}_hold{hold}_{state}']
                xx=m['logical_cost']['state_copy_inclusive_logical_byte_reduction_percent']
                yy=m['quality']['extra_baseline_success_failures']
                upper=max(upper,yy)
                x.append(xx);y.append(yy)
                offset={'freeze':(-28,4),'reset':(4,7),'template':(4,-12)}[state]
                ax.annotate(str(hold*10),(xx,yy),xytext=offset,textcoords='offset points',fontsize=8,color=colors[state])
            ax.plot(x,y,'o-',color=colors[state],label=state)
        ax.axhline(0,color='grey',lw=.8);ax.axvline(0,color='grey',lw=.8)
        ax.set_yscale('symlog',linthresh=5)
        ax.set_ylim(-.5,upper*1.5)
        ax.set(title=branch,xlabel='Logical activation + copy bytes avoided (%)',ylabel='New A+B baseline-success failures (count)')
        ax.grid(alpha=.2);ax.legend(fontsize=8)
    fig.suptitle('Quality versus modeled data movement; labels = hold in ms; symlog y-axis\nLogical demand + full snapshot bytes, not measured SRAM traffic or power.')
    fig.savefig(output/'quality_vs_logical_cost.png',dpi=180);plt.close(fig)
    print(output)


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--source',type=Path,required=True);p.add_argument('--output',type=Path,required=True)
    a=p.parse_args();main(a.source,a.output)
