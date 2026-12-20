/* KASITU Webs — Financial-controls commission register.
 * Database RPCs and append-only ledger are authoritative. Legacy commission
 * columns are displayed only as historical context and never mutated here.
 */
async function renderSalesCommissions(){
  title.textContent='Sales Commissions';
  if(currentRole!=='owner'){
    content.innerHTML='<div class="panel"><h2>Access restricted</h2><p>Only the business owner can configure commission terms, verify payments, allocate collections, approve commissions or record payouts.</p></div>';
    return;
  }
  content.innerHTML='<div class="panel"><p>Loading financial ledger…</p></div>';
  const db=window.kasituSupabase;
  const [leadR,partnerR,setupR,ledgerR,paymentR,invoiceR,cutoverR]=await Promise.all([
    db.from('sales_partner_leads').select('id,salesperson_id,business_name,contact_name,service_requested,status,created_at').order('created_at',{ascending:false}),
    db.from('sales_partners').select('user_id,full_name,email'),
    db.from('sales_partner_commission_setup').select('*'),
    db.from('commission_ledger_entries').select('*').order('created_at',{ascending:false}),
    db.from('payments').select('id,payment_number,invoice_id,client_name,amount,payment_date,method,reference,verification_status,created_at').order('created_at',{ascending:false}),
    db.from('invoices').select('id,invoice_number,client_name,total,balance_due,status,sales_partner_lead_id').order('created_at',{ascending:false}),
    db.from('financial_control_settings').select('cutover_at').maybeSingle()
  ]);
  const err=[leadR,partnerR,setupR,ledgerR,paymentR,invoiceR,cutoverR].find(x=>x.error);
  if(err){content.innerHTML='<div class="panel"><h2>Financial controls are not ready</h2><p>'+esc(err.error.message)+'</p><p>Check that the reviewed financial-controls migration has been installed in the staging database.</p></div>';return}
  const leads=leadR.data||[], partners=new Map((partnerR.data||[]).map(p=>[p.user_id,p]));
  const setups=new Map((setupR.data||[]).map(s=>[s.sales_partner_lead_id,s]));
  const ledger=ledgerR.data||[], payments=paymentR.data||[], invoices=invoiceR.data||[];
  const summarizeLedger=entries=>{
    const t={accrued:0,released:0,approved:0,paid:0};
    entries.forEach(e=>{
      const amount=Number(e.amount||0);
      if(e.entry_type==='accrual'||e.entry_type==='adjustment')t.accrued+=amount;
      else if(e.entry_type==='release')t.released+=amount;
      else if(e.entry_type==='approval')t.approved+=amount;
      else if(e.entry_type==='payout')t.paid+=amount;
      else if(e.entry_type==='reversal'){t.accrued-=amount;t.released-=amount;}
    });
    Object.keys(t).forEach(k=>t[k]=Math.max(0,Math.round((t[k]+Number.EPSILON)*100)/100));
    return t;
  };
  const totals=summarizeLedger(ledger);
  const cutover=cutoverR.data?.cutover_at;
  const pending=payments.filter(p=>p.verification_status==='pending_verification'&&cutover&&p.created_at>=cutover);
  const verifiedUnallocated=payments.filter(p=>p.verification_status==='verified'&&cutover&&p.created_at>=cutover);
  const fmt=(n)=>money(Number(n||0));
  const ledgerFor=id=>ledger.filter(e=>e.sales_partner_lead_id===id);
  const balance=(id,type)=>summarizeLedger(ledgerFor(id))[type];
  const options=(arr,selected,placeholder)=>'<option value="">'+placeholder+'</option>'+arr.map(x=>'<option value="'+esc(x.id)+'" '+(x.id===selected?'selected':'')+'>'+esc(x.invoice_number||x.payment_number)+' — '+esc(x.client_name||'')+'</option>').join('');
  content.innerHTML=
    '<div class="section-head"><div><h2>Financial commission controls</h2><p>Only new verified collections after cutover can qualify. Existing sales leads remain available for Owner configuration.</p></div><button class="btn" id="refreshFinancialCommissions">Refresh</button></div>'+
    '<div class="stats">'+
    '<div class="stat"><div class="stat-label">Accrued</div><div class="stat-value">'+fmt(totals.accrued)+'</div><div class="stat-note">Commission earned from verified collections</div></div>'+
    '<div class="stat"><div class="stat-label">Released</div><div class="stat-value">'+fmt(totals.released)+'</div><div class="stat-note">Available for Owner approval</div></div>'+
    '<div class="stat"><div class="stat-label">Approved</div><div class="stat-value">'+fmt(totals.approved)+'</div><div class="stat-note">Separate from payout</div></div>'+
    '<div class="stat"><div class="stat-label">Paid out</div><div class="stat-value">'+fmt(totals.paid)+'</div><div class="stat-note">Recorded outgoing payments</div></div></div>'+
    '<div class="panel"><div class="panel-head"><div><h3>Payment verification queue</h3><p class="panel-subtitle">Only the Owner can verify or reverse a payment. Rejected or legacy payments cannot be allocated.</p></div></div>'+
    (pending.length?'<div class="table-wrap"><table class="table"><thead><tr><th>Payment</th><th>Client</th><th>Date</th><th>Amount</th><th>Action</th></tr></thead><tbody>'+pending.map(p=>'<tr><td>'+esc(p.payment_number)+'</td><td>'+esc(p.client_name||'—')+'</td><td>'+esc(p.payment_date||'—')+'</td><td>'+fmt(p.amount)+'</td><td><button class="btn primary" data-verify-payment="'+esc(p.id)+'">Verify</button> <button class="btn" data-reject-payment="'+esc(p.id)+'">Reject</button></td></tr>').join('')+'</tbody></table></div>':'<div class="empty">No new payments are waiting for verification.</div>')+
    '<details style="margin-top:12px"><summary>Verified payments ('+verifiedUnallocated.length+')</summary><div class="table-wrap"><table class="table"><thead><tr><th>Payment</th><th>Client</th><th>Date</th><th>Amount</th><th>Action</th></tr></thead><tbody>'+verifiedUnallocated.map(p=>'<tr><td>'+esc(p.payment_number)+'</td><td>'+esc(p.client_name||'—')+'</td><td>'+esc(p.payment_date||'—')+'</td><td>'+fmt(p.amount)+'</td><td><button class="btn danger-btn" data-reverse-payment="'+esc(p.id)+'">Reverse</button></td></tr>').join('')+'</tbody></table></div></details></div>'+
    '<div class="panel"><div class="panel-head"><div><h3>Sales and commission setup</h3><p class="panel-subtitle">Original eligible service price is before client discount and excludes VAT and separately itemised pass-through costs. The discount reduces the collection target, not the commission base.</p></div></div>'+
    (leads.length?leads.map(l=>{
      const s=setups.get(l.id),p=partners.get(l.salesperson_id)||{},es=ledgerFor(l.id);
      const accrued=balance(l.id,'accrued'),released=balance(l.id,'released'),approved=balance(l.id,'approved'),paid=balance(l.id,'paid');
      const linked=invoices.filter(i=>i.sales_partner_lead_id===l.id);
      const verified=payments.filter(x=>x.verification_status==='verified'&&linked.some(i=>i.id===x.invoice_id));
      const unlinkedInvoices=invoices.filter(i=>!i.sales_partner_lead_id&&i.client_name===l.business_name);
      return '<div class="panel" style="margin-top:14px"><div class="panel-head"><div><h3>'+esc(l.business_name)+'</h3><p class="panel-subtitle">'+esc(p.full_name||p.email||'Salesperson')+' · '+esc(l.service_requested)+' · '+esc(l.status)+'</p></div><span class="badge">'+(s?'Financial terms configured':'Needs financial setup')+'</span></div>'+
      (s?'<div class="stats"><div class="stat"><div class="stat-label">Accrued</div><div class="stat-value">'+fmt(accrued)+'</div></div><div class="stat"><div class="stat-label">Released</div><div class="stat-value">'+fmt(released)+'</div></div><div class="stat"><div class="stat-label">Approved</div><div class="stat-value">'+fmt(approved)+'</div></div><div class="stat"><div class="stat-label">Paid</div><div class="stat-value">'+fmt(paid)+'</div></div></div>'+
      '<p><strong>Original agreed price:</strong> '+fmt(s.original_service_price)+' · <strong>Commission basis:</strong> '+fmt(s.commission_basis_amount)+' · <strong>Discount:</strong> '+fmt(s.client_discount)+' · <strong>Collection target:</strong> '+fmt(s.payable_eligible_service_amount)+' · <strong>Release:</strong> '+esc(s.release_preference)+' · <strong>Rate:</strong> '+(s.approved_rate?esc(s.approved_rate)+'%':'Monthly tier (12.3% for sales 1–4; 13% from sale 5)')+'</p>':
      '<form data-commission-setup="'+esc(l.id)+'" class="form-grid"><div class="field"><label>Original agreed service selling price before client discount (R) *</label><input name="original_service_price" type="number" min="0.01" step="0.01" required></div><div class="field"><label>Client discount (R)</label><input name="client_discount" type="number" min="0" step="0.01" value="0"></div><div class="field"><label>VAT amount to exclude from commission and eligible collections (R)</label><input name="vat_excluded" type="number" min="0" step="0.01" value="0"></div><div class="field"><label>Separately itemised pass-through costs to exclude (R)</label><input name="pass_through_excluded" type="number" min="0" step="0.01" value="0"></div><div class="field"><label>Commission release preference</label><select name="release_preference"><option value="per_verified_instalment">Per verified instalment</option><option value="after_all_invoices_paid">After all linked invoices are paid</option></select></div><div class="field"><label>Exceptional rate</label><select name="exceptional_rate"><option value="">Standard monthly tier (12.3% / 13%)</option><option value="14">14% Owner-approved exception</option></select></div><div class="field" style="grid-column:1/-1"><label>14% exception reason (required only for 14%)</label><input name="exceptional_rate_reason" placeholder="Document the reason for the exception"></div><div class="form-actions"><button class="btn primary">Save financial terms</button></div></form>')+
      (s&&s.release_preference==='after_all_invoices_paid'?'<p><strong>Invoice-set finalisation:</strong> '+(s.invoice_set_finalized_at?'Finalised on '+esc(new Date(s.invoice_set_finalized_at).toLocaleString('en-ZA')):'Not finalised. Link every invoice for this sale before finalising.')+' <button class="btn" data-finalize-invoice-set="'+esc(l.id)+'" '+(s.invoice_set_finalized_at?'disabled':'')+'>Finalise invoice set</button></p>':'')+
      (s?'<div class="form-grid" style="margin-top:14px"><div class="field"><label>Link invoice to this sale</label><select data-link-invoice="'+esc(l.id)+'">'+options(invoices.filter(i=>!i.sales_partner_lead_id||i.sales_partner_lead_id===l.id).map(i=>({id:i.id,invoice_number:i.invoice_number,client_name:i.client_name})), '', 'Select invoice…')+'</select></div><div class="field" style="align-self:end"><button class="btn" data-link-sale="'+esc(l.id)+'">Link invoice</button></div><div class="field"><label>Verified payment to allocate</label><select data-allocate-payment="'+esc(l.id)+'">'+options(verified.map(x=>({id:x.id,payment_number:x.payment_number,client_name:x.client_name})), '', 'Select verified payment…')+'</select></div><div class="field"><label>Eligible service amount received (R)</label><input data-allocate-amount="'+esc(l.id)+'" type="number" min="0.01" step="0.01"></div><div class="field" style="align-self:end"><button class="btn primary" data-allocate-sale="'+esc(l.id)+'">Allocate collection</button></div></div>'+
      '<div class="form-grid" style="margin-top:14px"><div class="field"><label>Amount to approve (R)</label><input data-approve-amount="'+esc(l.id)+'" type="number" min="0.01" step="0.01" max="'+Math.max(0,released-approved)+'" value="'+Math.max(0,released-approved).toFixed(2)+'"></div><div class="field" style="align-self:end"><button class="btn" data-approve-sale="'+esc(l.id)+'">Approve released commission</button></div><div class="field"><label>Payout amount (R)</label><input data-payout-amount="'+esc(l.id)+'" type="number" min="0.01" step="0.01" max="'+Math.max(0,approved-paid)+'" value="'+Math.max(0,approved-paid).toFixed(2)+'"></div><div class="field"><label>Payout method</label><input data-payout-method="'+esc(l.id)+'" value="EFT"></div><div class="field"><label>Payout reference</label><input data-payout-reference="'+esc(l.id)+'" placeholder="Bank / transaction reference"></div><div class="field" style="align-self:end"><button class="btn primary" data-payout-sale="'+esc(l.id)+'">Record payout</button></div></div>'+
      '<details style="margin-top:12px"><summary>Ledger history ('+es.length+')</summary><div class="table-wrap"><table class="table"><thead><tr><th>Date</th><th>Entry</th><th>Amount</th><th>Rate</th><th>Reference</th></tr></thead><tbody>'+es.map(e=>'<tr><td>'+esc(new Date(e.created_at).toLocaleString('en-ZA'))+'</td><td>'+esc(e.entry_type)+'</td><td>'+fmt(e.amount)+'</td><td>'+esc(e.commission_rate||'—')+'</td><td>'+esc(e.reference||e.reason||'—')+'</td></tr>').join('')+'</tbody></table></div></details>':'')+
      '</div>';
    }).join(''):'<div class="empty">No sales-partner leads found.</div>')+'</div>';
  document.getElementById('refreshFinancialCommissions')?.addEventListener('click',renderSalesCommissions);
}
document.addEventListener('submit',async e=>{
  const f=e.target.closest('[data-commission-setup]');if(!f)return;
  e.preventDefault();if(currentRole!=='owner')return;
  const id=f.dataset.commissionSetup,v=Object.fromEntries(new FormData(f).entries());
  const args={p_sales_partner_lead_id:id,p_original_service_price:Number(v.original_service_price),p_client_discount:Number(v.client_discount||0),p_vat_excluded:Number(v.vat_excluded||0),p_pass_through_excluded:Number(v.pass_through_excluded||0),p_release_preference:v.release_preference,p_exceptional_rate:v.exceptional_rate?Number(v.exceptional_rate):null,p_exceptional_rate_reason:v.exceptional_rate_reason||null};
  const {error}=await window.kasituSupabase.rpc('configure_sales_partner_commission',args);
  if(error){alert('Could not save financial terms: '+error.message);return}
  alert('Financial terms saved.');await renderSalesCommissions();
});
document.addEventListener('click',async e=>{
  const b=e.target.closest('button');if(!b)return;
  if(currentRole!=='owner')return;
  const reverse=b.dataset.reversePayment;
  if(reverse){
    const reason=prompt('Reason for reversing this verified payment:');
    if(reason===null)return;
    if(!reason.trim()){alert('A reversal reason is required.');return}
    if(!confirm('Reverse this payment? Its invoice balance will be recalculated. Payments already allocated to commission must be corrected first.'))return;
    const {error}=await window.kasituSupabase.rpc('reverse_verified_business_payment',{p_payment_id:reverse,p_reason:reason.trim()});
    if(error){alert(error.message);return}
    alert('Payment reversed and retained in the audit history.');
    await renderSalesCommissions();return;
  }
  const id=b.dataset.verifyPayment||b.dataset.rejectPayment;
  if(id){
    const approved=!!b.dataset.verifyPayment;
    const reason=approved?null:prompt('Reason for rejecting this payment:');
    if(!approved&&reason===null)return;
    if(!confirm((approved?'Verify':'Reject')+' this payment?'))return;
    const {error}=await window.kasituSupabase.rpc('verify_business_payment',{p_payment_id:id,p_approved:approved,p_reason:reason||null});
    if(error){alert(error.message);return}await renderSalesCommissions();return;
  }
  const link=b.dataset.linkSale;
  if(link){
    const invoiceId=document.querySelector('[data-link-invoice="'+link+'"]')?.value;
    if(!invoiceId){alert('Select an invoice first.');return}
    const {error}=await window.kasituSupabase.rpc('link_invoice_to_sales_partner_lead',{p_invoice_id:invoiceId,p_sales_partner_lead_id:link});
    if(error){alert(error.message);return}await renderSalesCommissions();return;
  }
  const allocate=b.dataset.allocateSale;
  if(allocate){
    const paymentId=document.querySelector('[data-allocate-payment="'+allocate+'"]')?.value;
    const amount=Number(document.querySelector('[data-allocate-amount="'+allocate+'"]')?.value||0);
    if(!paymentId||amount<=0){alert('Select a verified payment and enter the eligible service amount.');return}
    const payment=(await window.kasituSupabase.from('payments').select('invoice_id').eq('id',paymentId).maybeSingle()).data;
    if(!payment?.invoice_id){alert('The selected payment must be linked to an invoice.');return}
    const {error}=await window.kasituSupabase.rpc('allocate_verified_commission_collection',{p_sales_partner_lead_id:allocate,p_payment_id:paymentId,p_invoice_id:payment.invoice_id,p_eligible_service_amount:amount});
    if(error){alert(error.message);return}await renderSalesCommissions();return;
  }
  const finalize=b.dataset.finalizeInvoiceSet;
  if(finalize){
    if(!confirm('Confirm that every invoice for this sale has been linked? Once finalised, new invoices cannot be linked without a controlled correction.'))return;
    const {error}=await window.kasituSupabase.rpc('finalize_sales_partner_invoice_set',{p_sales_partner_lead_id:finalize});
    if(error){alert(error.message);return}
    await renderSalesCommissions();return;
  }
  const approve=b.dataset.approveSale;
  if(approve){
    const amount=Number(document.querySelector('[data-approve-amount="'+approve+'"]')?.value||0);
    if(amount<=0||!confirm('Approve '+money(amount)+' of released commission?'))return;
    const {error}=await window.kasituSupabase.rpc('approve_sales_partner_commission',{p_sales_partner_lead_id:approve,p_amount:amount,p_reference:'Owner approval'});
    if(error){alert(error.message);return}await renderSalesCommissions();return;
  }
  const payout=b.dataset.payoutSale;
  if(payout){
    const amount=Number(document.querySelector('[data-payout-amount="'+payout+'"]')?.value||0);
    const method=document.querySelector('[data-payout-method="'+payout+'"]')?.value||'';
    const reference=document.querySelector('[data-payout-reference="'+payout+'"]')?.value||'';
    if(amount<=0||!method.trim()||!reference.trim()){alert('Enter payout amount, method and reference.');return}
    if(!confirm('Confirm that '+money(amount)+' has actually been paid to the salesperson?'))return;
    const {error}=await window.kasituSupabase.rpc('record_sales_partner_commission_payout',{p_sales_partner_lead_id:payout,p_amount:amount,p_method:method,p_reference:reference});
    if(error){alert(error.message);return}await renderSalesCommissions();return;
  }
});
document.addEventListener('click',e=>{if(e.target.closest('.nav-item[data-view="commissions"]'))renderSalesCommissions()});
