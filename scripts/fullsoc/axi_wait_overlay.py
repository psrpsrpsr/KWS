"""Simulation-only AXI wait insertion at the NPU/SoC boundary."""
def insert_waits(source):
    body=['// Test-only backpressure: keep all payloads and accepted transactions intact.','integer probe_stall_count=0;']
    for channel in ['ar','aw','w','r','b']:
        outbound=channel in ['ar','aw','w']
        body+=['logic probe_%svalid, probe_%sready;'%(channel,channel),'logic [1:0] probe_%s_count;'%channel]
        for signal in ['valid','ready']:
            old='.m_axi_%s%s(npu_%s%s)'%(channel,signal,channel,signal)
            new='.m_axi_%s%s(probe_%s%s)'%(channel,signal,channel,signal)
            assert source.count(old)==1,old
            source=source.replace(old,new)
        if outbound:
            body+=['assign npu_%svalid=probe_%svalid && (&probe_%s_count);'%(channel,channel,channel),'assign probe_%sready=npu_%sready && (&probe_%s_count);'%(channel,channel,channel)]
        else:
            body+=['assign probe_%svalid=npu_%svalid && (&probe_%s_count);'%(channel,channel,channel),'assign npu_%sready=probe_%sready && (&probe_%s_count);'%(channel,channel,channel)]
        body+=['always_ff @(posedge clk_i or negedge rst_ni) begin',"if(!rst_ni) probe_%s_count<=0;"%channel,'else if(npu_%svalid && npu_%sready) probe_%s_count<=0;'%(channel,channel,channel),'else if(!(&probe_%s_count)) probe_%s_count<=probe_%s_count+1\'b1;'%(channel,channel,channel),'end']
    body+=['always @(posedge clk_i) if(rst_ni && ('+' || '.join('(%s_%svalid && !(&probe_%s_count))'%('probe' if c in ['ar','aw','w'] else 'npu',c,c) for c in ['ar','aw','w','r','b'])+')) probe_stall_count<=probe_stall_count+1;','final begin $display("FULLSOC_AXI_WAIT_CYCLES %0d",probe_stall_count); end']
    decl=[line for line in body if line.startswith(('logic ', 'integer '))]
    logic=[line for line in body if line not in decl]
    at=source.index(');')+2
    source=source[:at]+'\n'+'\n'.join(decl)+'\n'+source[at:]
    return source.replace('endmodule','\n'.join(logic)+'\nendmodule')
