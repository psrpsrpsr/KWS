"""Render the frozen decision evidence; no training or evaluation."""
import json
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib import font_manager

HERE=Path(__file__).parent
OUT=HERE/'optimization_decision'

def main():
    font=font_manager.FontProperties(fname='C:/Windows/Fonts/msyh.ttc').get_name()
    plt.rcParams.update({'font.family':font,'axes.unicode_minus':False,'font.size':11,
                         'axes.spines.top':False,'axes.spines.right':False,'savefig.facecolor':'#f5f7fb'})
    evidence=json.loads((OUT/'accuracy_evidence.json').read_text(encoding='utf-8'))
    costs=json.loads((OUT/'hardware_costs.json').read_text(encoding='utf-8'))['candidates']
    rows=evidence['decision_rows'];results=evidence['frozen_results']
    blue,teal,orange,red='#3474c6','#148779','#d98b28','#bd4c56'
    fig=plt.figure(figsize=(18,13),facecolor='#f5f7fb')
    grid=fig.add_gridspec(3,3,left=.07,right=.97,top=.81,bottom=.12,hspace=.95,wspace=.38,height_ratios=[1.1,1.2,.9])
    fig.text(.055,.955,'BC-ResNet 轻量化：如何做取舍',fontsize=25,weight='bold',color='#152c43')
    fig.text(.055,.918,'Speech Commands v1 · 非因果 · seed0  |  准确率取已完成实验，硬件计数取项目统计脚本',fontsize=12,color='#536478')
    fig.text(.055,.889,'分图比较各自的基线；验证集与测试集不混排，QAT不计作额外结构压缩。',fontsize=11,color='#536478')
    def style(ax,title,sub):
        ax.set_facecolor('white');ax.set_title(title,loc='left',fontsize=14,weight='bold',pad=38)
        ax.text(0,1.07,sub,transform=ax.transAxes,color='#66758a',fontsize=10)
        ax.grid(axis='x',alpha=.12);ax.set_axisbelow(True)
    ax=fig.add_subplot(grid[0,0]);style(ax,'① QAT：恢复量化精度','同一4488 ReLU模型 · 测试集3081条')
    labels=['FP32','MSE PTQ','QAT（20轮）'];vals=[results[k]['accuracy_pct'] for k in ['fp32','mse_ptq_w8a8','qat_seed0_w8a8']]
    ax.barh(labels,vals,color=[blue,orange,teal],height=.55);ax.invert_yaxis();ax.set_xlim(0,104)
    for i,v in enumerate(vals):ax.text(v+1,i,f'{v:.3f}%',va='center',fontsize=10)
    ax.set_xlabel('测试准确率（%）')
    ax.text(0,-.4,f'QAT比PTQ恢复 +{vals[2]-vals[1]:.3f} 个百分点\n权重行与访存计数相对PTQ均不变',transform=ax.transAxes,color=teal,fontsize=11)
    ax=fig.add_subplot(grid[0,1]);style(ax,'② 剪枝：宽度越小，精度压力越大','验证集3093条 · W2/W3/W4各微调20轮')
    names=['原模型','W4 · 881212','W2 · 8488','W3 · 4488']
    values=[evidence['baseline_fp32_valid']['accuracy_pct']]
    for name in ['w4','w2','w3']:
        values.append(json.loads((HERE/f'runs/{name}_channels_seed0/status.json').read_text(encoding='utf-8'))['best_validation_accuracy_pct'])
    ax.barh(names,values,color=[blue,teal,orange,red],height=.55);ax.invert_yaxis();ax.set_xlim(0,108)
    for i,v in enumerate(values):ax.text(v+1,i,f'{v:.3f}%',va='center',fontsize=10)
    ax.set_xlabel('验证准确率（%）')
    ax.text(0,-.4,'W1测试：95.586%，比原模型低0.617个百分点\nW1训练预算不同；未混入本验证集比较',transform=ax.transAxes,color='#536478',fontsize=10)
    ax=fig.add_subplot(grid[0,2]);style(ax,'③ 激活：ReLU需经过微调','全宽模型 · 同预算配对20轮 · 测试集3081条')
    act={a:json.loads((HERE/f'runs/a1_activation_seed0/{a}_mse/official_test_report.json').read_text(encoding='utf-8')) for a in ['silu','relu']}
    x=np.arange(2);w=.32
    for i,(a,c) in enumerate([('silu',blue),('relu',teal)]):
        ys=[act[a][k]['accuracy_pct'] for k in ['fp32_official_test','mse_ptq_official_test']]
        bars=ax.bar(x+(i-.5)*w,ys,w,label=a.upper(),color=c)
        for b,v in zip(bars,ys):ax.text(b.get_x()+w/2,v+.04,f'{v:.3f}',ha='center',fontsize=9)
    ax.set_xticks(x,['FP32','MSE PTQ']);ax.set_ylim(95.8,96.85);ax.set_ylabel('测试准确率（%，局部纵轴）');ax.legend(frameon=False,loc='upper right',fontsize=9)
    ax.grid(axis='y',alpha=.15)
    ax.text(0,-.4,'ReLU代价：FP32 −0.292 / PTQ −0.195 个百分点\n直接替换不训练：验证准确率仅64.597%',transform=ax.transAxes,color=red,fontsize=10)
    ax=fig.add_subplot(grid[1,:]);style(ax,'硬件收益：权重行、访存请求与参数分别看','全部相对原始全宽SiLU结构；QAT与同结构PTQ的计数相同')
    keys=['w1','w4','w2','w3','original_relu'];labels=['W1 · 881616','W4 · 881212','W2 · 8488','W3 · 4488','全宽 ReLU']
    x=np.arange(len(keys));w=.23;base=costs['original_silu']
    for offset,field,title,c in [(-1,'weight_storage_rows_16B','Weight占用行减少',blue),(0,'requests','总访存请求减少',teal),(1,'trainable_params','训练参数减少',orange)]:
        get=lambda d:d['memory']['memory_port_requests'] if field=='requests' else d[field]
        yy=[100*(1-get(costs[k])/get(base)) for k in keys]
        bars=ax.bar(x+offset*w,yy,w,label=title,color=c)
        for b,v in zip(bars,yy):ax.text(b.get_x()+w/2,v+.9,f'{v:.1f}%',ha='center',fontsize=10)
    ax.set_xticks(x,labels);ax.set_ylim(0,76);ax.set_ylabel('相对减少（%）');ax.legend(ncol=3,frameon=False,loc='upper left');ax.grid(axis='y',alpha=.15)
    ax.text(0,-.24,'原始结构：429行 / 909,054次总请求 / 9,232参数。ReLU权重行和参数不变，省去SiLU查表。',transform=ax.transAxes,fontsize=10,color='#536478')
    ax=fig.add_subplot(grid[2,:]);ax.axis('off')
    ax.text(0,1.05,'重训前置条件与建议',fontsize=14,weight='bold',color='#152c43')
    cells=[['QAT','同源FP32权重＋训练集MSE尺度＋STE封装；冻结BN/SSN运行统计','量化掉点明显时使用'],
           ['通道剪枝','原模型权重＋通道排名/索引＋残差与SSN一致切片；微调后重新校准','优先W1，W4作折中备选'],
           ['SiLU → ReLU','显式替换12个激活＋同预算对照微调＋重新校准','接受小幅精度代价时选择']]
    table=ax.table(cellText=cells,colLabels=['方向','前置条件','建议'],cellLoc='left',colLoc='left',colWidths=[.13,.64,.23],bbox=[0,.1,1,.82])
    table.auto_set_font_size(False);table.set_fontsize(11)
    for (r,c),cell in table.get_celld().items():
        cell.set_edgecolor('#dce4ee');cell.set_facecolor('#e9eff7' if r==0 else 'white')
        if r==0:cell.set_text_props(weight='bold',color='#152c43')
    fig.text(.055,.068,'范围：v1历史实验，不能直接外推到v2全因果；单seed无跨seed标准误。硬件为解析计数，非RTL实测时间或能耗。',fontsize=10,color='#536478')
    fig.text(.055,.042,'出处：同目录 DECISION_TABLE.md（逐项报告及论文链接）／hardware_costs.json／accuracy_evidence.json。生成：2026-10-18。',fontsize=10,color='#536478')
    for ext in ['png','pdf','svg']:fig.savefig(OUT/f'DECISION_OVERVIEW.{ext}',dpi=180)
    print(OUT/'DECISION_OVERVIEW.png')

if __name__=='__main__':main()
