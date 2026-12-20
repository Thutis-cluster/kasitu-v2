(() => {
  const $ = (id) => document.getElementById(id);
  const say = (id, message) => { $(id).textContent = message || ''; };
  if (!window.supabase || !window.KASITU_SUPABASE_URL || !window.KASITU_SUPABASE_PUBLISHABLE_KEY) {
    say('loginMessage', 'Portal configuration did not load. Please refresh or contact KASITU management.'); return;
  }
  const db = window.supabase.createClient(window.KASITU_SUPABASE_URL, window.KASITU_SUPABASE_PUBLISHABLE_KEY);
  if (window.emailjs) window.emailjs.init({ publicKey: 'a3wBtn2bKfskDS4Sa' });
  let profile = null, leads = [], currentUserId = null;
  const money = (n) => new Intl.NumberFormat('en-ZA',{style:'currency',currency:'ZAR'}).format(Number(n||0));
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  async function loadProfile(user) {
    const {data,error}=await db.from('sales_partners').select('full_name,status,commission_rate').eq('user_id',user.id).maybeSingle();
    if(error) throw error;
    if(!data || data.status!=='active') throw new Error('This account is not an active sales partner. Please contact KASITU management.');
    profile=data; $('partnerName').textContent=data.full_name||user.email||'Sales Partner'; $('commissionRate').textContent='12.3%';
  }
  async function loadLeads() {
    if (!currentUserId) throw new Error('Please sign in again to view your leads.');
    $('leadList').innerHTML='<p class="muted">Refreshing leads…</p>';
    const [leadResult, ledgerResult] = await Promise.all([
      db.from('sales_partner_leads')
        .select('id,business_name,contact_name,service_requested,status,manager_notes,updated_at,created_at')
        .eq('salesperson_id', currentUserId).order('created_at',{ascending:false}),
      db.from('commission_ledger_entries')
        .select('id,sales_partner_lead_id,entry_type,amount,commission_rate,reference,method,reason,created_at')
        .eq('salesperson_id', currentUserId).order('created_at',{ascending:false})
    ]);
    if (leadResult.error) throw leadResult.error;
    if (ledgerResult.error) throw ledgerResult.error;
    leads=leadResult.data||[];
    const entries=ledgerResult.data||[];
    const totals={accrued:0,released:0,approved:0,paid:0};
    const bySale=new Map();
    const add=(target,key,value)=>{target[key]=(target[key]||0)+value;};
    for(const entry of entries){
      const amount=Number(entry.amount||0);
      const sale=bySale.get(entry.sales_partner_lead_id)||{accrued:0,released:0,approved:0,paid:0};
      if(entry.entry_type==='accrual'){add(totals,'accrued',amount);add(sale,'accrued',amount);}
      else if(entry.entry_type==='adjustment'){add(totals,'accrued',amount);add(sale,'accrued',amount);}
      else if(entry.entry_type==='reversal'){add(totals,'accrued',-amount);add(sale,'accrued',-amount);add(totals,'released',-amount);add(sale,'released',-amount);}
      else if(entry.entry_type==='release'){add(totals,'released',amount);add(sale,'released',amount);}
      else if(entry.entry_type==='approval'){add(totals,'approved',amount);add(sale,'approved',amount);}
      else if(entry.entry_type==='payout'){add(totals,'paid',amount);add(sale,'paid',amount);}
      bySale.set(entry.sales_partner_lead_id,sale);
    }
    const accrued=Math.max(0,totals.accrued), released=Math.max(0,totals.released);
    const approved=Math.max(0,totals.approved), paid=Math.max(0,totals.paid);
    $('totalLeads').textContent=leads.length;
    $('wonLeads').textContent=leads.filter(l=>l.status==='Won').length;
    $('commissionTotal').textContent=money(accrued);
    $('releasedTotal').textContent=money(released);
    $('approvedTotal').textContent=money(approved);
    $('paidTotal').textContent=money(paid);
    $('outstandingTotal').textContent=money(Math.max(0,released-paid));
    $('leadList').innerHTML=leads.length?leads.map(l=>{
      const ledger=bySale.get(l.id)||{accrued:0,released:0,approved:0,paid:0};
      const outcome=l.status==='Won'?'<div class="manager-update success"><strong>Purchase confirmed by management</strong><p>Commission figures below are taken from your financial ledger. Release and payment depend on verified collections and Owner approval.</p></div>':l.status==='Lost'?'<div class="manager-update lost"><strong>Management update: purchase did not proceed</strong><p>This enquiry is marked as not purchased. No commission is due for this lead.'+(l.manager_notes?' Management note: '+esc(l.manager_notes):'')+'</p></div>':l.manager_notes?'<div class="manager-update"><strong>Message from KASITU management</strong><p>'+esc(l.manager_notes)+'</p></div>':'';
      const financial=l.status==='Won'?'<div class="sale-ledger"><span>Accrued <b>'+money(Math.max(0,ledger.accrued))+'</b></span><span>Released <b>'+money(Math.max(0,ledger.released))+'</b></span><span>Approved <b>'+money(Math.max(0,ledger.approved))+'</b></span><span>Paid <b>'+money(Math.max(0,ledger.paid))+'</b></span></div>':'';
      return '<article class="lead-card"><div class="lead-card-head"><strong>'+esc(l.business_name)+'</strong><span class="badge '+(l.status==='Won'?'won':'')+'">'+esc(l.status)+'</span></div><p>'+esc(l.contact_name)+' · '+esc(l.service_requested)+'<br>Submitted '+esc(new Date(l.created_at).toLocaleDateString('en-ZA'))+'</p>'+outcome+financial+'</article>';
    }).join(''):'<div class="empty">No leads submitted yet. Use the form to send your first client enquiry.</div>';
  }
  async function showPortal(user) {
    currentUserId = user.id;
    await loadProfile(user);
    $('loginPanel').hidden=true; $('portal').hidden=false; $('signOut').hidden=false;
    await loadLeads();
  }
  $('loginForm').addEventListener('submit',async e=>{
    e.preventDefault(); const btn=e.submitter; if(btn)btn.disabled=true; say('loginMessage','Signing in securely…');
    try { const {error}=await db.auth.signInWithPassword({email:$('email').value.trim(),password:$('password').value}); if(error)throw error; const {data}=await db.auth.getUser(); await showPortal(data.user); say('loginMessage',''); }
    catch(err){await db.auth.signOut();say('loginMessage',err.message||'Could not sign in.');if(btn)btn.disabled=false;}
  });
  $('leadForm').addEventListener('submit',async e=>{
    e.preventDefault(); const form=e.currentTarget; const btn=$('submitLead'); btn.disabled=true; say('leadMessage','Sending lead securely to management…');
    const f=new FormData(form);
    try{
      const {data,error}=await db.rpc('submit_sales_partner_lead',{p_business_name:f.get('business_name'),p_contact_name:f.get('contact_name'),p_phone:f.get('phone'),p_email:f.get('email')||'',p_service_requested:f.get('service_requested'),p_notes:f.get('notes')||''});
      if(error)throw error;
      const leadReference=String(data).slice(0,8).toUpperCase();
      // The database save is authoritative; email notification is a separate best-effort step.
      let notificationMessage=' Lead saved, but the email notification could not be sent. Please contact management if urgent.';
      try {
        if (!window.emailjs) throw new Error('EmailJS did not load.');
        const { data: authData } = await db.auth.getUser();
        const salespersonEmail = authData.user?.email || 'Not available';
        const clientEmail = String(f.get('email') || '');
        const clientPhone = String(f.get('phone') || '');
        const businessName = String(f.get('business_name') || '');
        const contactName = String(f.get('contact_name') || '');
        const serviceRequested = String(f.get('service_requested') || '');
        const notes = String(f.get('notes') || '');
        await window.emailjs.send('service_9a3fush','template_3lwzm3g',{
          name: contactName,
          email: clientEmail || 'Not provided',
          phone: clientPhone,
          company: businessName,
          subject: 'New Sales Partner Lead — ' + leadReference,
          message: [
            'NEW SALES PARTNER LEAD',
            'Lead reference: ' + leadReference,
            'Salesperson name: ' + (profile.full_name || 'Sales Partner'),
            'Salesperson email: ' + salespersonEmail,
            'Client contact person: ' + contactName,
            'Client email: ' + (clientEmail || 'Not provided'),
            'Service requested: ' + serviceRequested,
            'Additional notes: ' + (notes || 'None'),
            'Submitted: ' + new Date().toLocaleString('en-ZA')
          ].join('\n'),
          selected_package: serviceRequested,
          selected_extras: notes || 'None',
          estimated_total: 'Not quoted yet — pending management review'
        });
        notificationMessage=' Email notification sent to KASITU management.';
      } catch(notificationError) {
        console.error('Lead saved; EmailJS notification failed:', notificationError);
      }
      form.reset();
      say('leadMessage','Lead saved successfully. Reference: '+leadReference+'.'+notificationMessage);
      await loadLeads();
    }catch(err){say('leadMessage',err.message||'Lead could not be sent. Please try again.');}
    finally{btn.disabled=false;}
  });
  $('refresh').addEventListener('click',()=>loadLeads().catch(e=>say('leadMessage',e.message)));
  $('signOut').addEventListener('click',async()=>{await db.auth.signOut();location.reload();});
  db.auth.onAuthStateChange((event,session)=>{if(event==='SIGNED_OUT'){profile=null;leads=[];currentUserId=null;$('portal').hidden=true;$('loginPanel').hidden=false;$('signOut').hidden=true;}});
  db.auth.getSession().then(async({data,error})=>{if(error)throw error;if(data.session){try{await showPortal(data.session.user);}catch(e){say('loginMessage',e.message);await db.auth.signOut();}}}).catch(e=>say('loginMessage',e.message));
})();