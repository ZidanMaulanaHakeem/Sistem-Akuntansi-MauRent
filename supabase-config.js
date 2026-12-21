// MauRent Supabase v2 CDN client + data access layer
const MAURENT_CONFIG = {
  url: localStorage.getItem('maurent_supabase_url') || 'https://mytahbgrhklhoyygijgg.supabase.co',
  anonKey: localStorage.getItem('maurent_supabase_anon') || 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im15dGFoYmdyaGtsaG95eWdpamdnIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODk5OTYyNzQsImV4cCI6MjEwNTU3MjI3NH0._8ppUEOnQC3xmg7OeOIcwvUnk78j1EOWOthSz0VLKek'
};
const DEMO_MODE = new URLSearchParams(window.location.search).get('demo') === '1';
let sb = null;
if (!DEMO_MODE && window.supabase && MAURENT_CONFIG.url && MAURENT_CONFIG.anonKey) sb = window.supabase.createClient(MAURENT_CONFIG.url, MAURENT_CONFIG.anonKey);

const DemoDB = {
  key:'maurent_demo_v2',
  load(){const db=JSON.parse(localStorage.getItem(this.key)||'null')||this.seed();return this.ensureAccounting(db)},
  save(db){localStorage.setItem(this.key,JSON.stringify(db));return db},
  ensureAccounting(db){
    db.accountingAccounts ||= [
      {id:'a1101',account_code:'1101',name:'Kas dan Bank',account_type:'asset',normal_balance:'debit',is_cash:true},
      {id:'a1201',account_code:'1201',name:'Piutang Usaha',account_type:'asset',normal_balance:'debit'},
      {id:'a2101',account_code:'2101',name:'Uang Muka Sewa / Pendapatan Diterima di Muka',account_type:'liability',normal_balance:'credit'},
      {id:'a3101',account_code:'3101',name:'Saldo Laba',account_type:'equity',normal_balance:'credit'},
      {id:'a4101',account_code:'4101',name:'Pendapatan Sewa',account_type:'income',normal_balance:'credit'},
      {id:'a4201',account_code:'4201',name:'Pendapatan Denda',account_type:'income',normal_balance:'credit'},
      {id:'a5101',account_code:'5101',name:'Beban Maintenance',account_type:'expense',normal_balance:'debit'},
      {id:'a2201',account_code:'2201',name:'Utang Maintenance',account_type:'liability',normal_balance:'credit'}
    ];
    if(!db.accountingAccounts.some(account=>account.account_code==='2201')){
      db.accountingAccounts.push({id:'a2201',account_code:'2201',name:'Utang Maintenance',account_type:'liability',normal_balance:'credit'});
    }
    db.accountingEntries ||= [];
    db.accountingLines ||= [];
    if(!db.accountingDemoSeeded){
      const source=db.revenue.find(x=>x.revenue_type==='unearned_revenue');
      if(source){
        const entryId='demo-opening-advance';
        db.accountingEntries.push({id:entryId,entry_number:1,entry_date:source.transaction_date,description:'[DEMO] Uang muka sewa diterima',source_type:'rental_advance_receipt',source_id:source.id,posted_at:new Date().toISOString()});
        db.accountingLines.push(
          {id:'demo-line-cash',journal_entry_id:entryId,account_id:'a1101',debit:Number(source.amount_recognized),credit:0},
          {id:'demo-line-advance',journal_entry_id:entryId,account_id:'a2101',debit:0,credit:Number(source.amount_recognized)}
        );
      }
      db.accountingDemoSeeded=true;
      this.save(db);
    }
    let revenueChanged=false;
    for(const order of db.orders.filter(x=>x.order_status==='completed'&&db.accountingEntries.some(entry=>entry.source_type==='rental_completion'&&entry.source_id===x.id))){
      const advances=db.revenue.filter(x=>x.order_id===order.id&&x.revenue_type==='unearned_revenue');
      const advanceTotal=advances.reduce((sum,x)=>sum+Number(x.amount_recognized),0);
      if(advances.length&&advanceTotal<=Number(order.total_amount)){
        for(const revenue of advances){revenue.revenue_type='earned_revenue';revenue.recognition_date||=order.end_date;revenueChanged=true}
      }
    }
    if(revenueChanged)this.save(db);
    return db;
  },
  postJournal(db,{date,description,sourceType,sourceId,lines}){
    if(db.accountingEntries.some(x=>x.source_type===sourceType&&x.source_id===sourceId))return;
    const debit=lines.reduce((sum,line)=>sum+Number(line.debit||0),0),credit=lines.reduce((sum,line)=>sum+Number(line.credit||0),0);
    if(debit<=0||Math.abs(debit-credit)>=0.01)throw new Error('Jurnal demo tidak seimbang');
    const id=crypto.randomUUID(),accountMap=Object.fromEntries(db.accountingAccounts.map(x=>[x.account_code,x.id]));
    db.accountingEntries.push({id,entry_number:db.accountingEntries.reduce((max,x)=>Math.max(max,Number(x.entry_number)||0),0)+1,entry_date:date,description,source_type:sourceType,source_id:sourceId,posted_at:new Date().toISOString()});
    for(const line of lines){const accountId=accountMap[line.account_code];if(!accountId)throw new Error(`Akun ${line.account_code} tidak ditemukan`);db.accountingLines.push({id:crypto.randomUUID(),journal_entry_id:id,account_id:accountId,debit:Number(line.debit||0),credit:Number(line.credit||0),description:line.description||null})}
  },
  seed(){const db={profiles:[{id:'demo',full_name:'MauRent Admin',role:'admin'}],items:[
    {id:'i1',item_code:'AUD-001',name:'Line Array Sound System',category:'Sound System',total_stock:8,rented_stock:3,maintenance_stock:0,rental_rate_per_day:250000,status:'ready'},
    {id:'i2',item_code:'MIC-001',name:'Wireless Microphone',category:'Microphone',total_stock:20,rented_stock:6,maintenance_stock:2,rental_rate_per_day:75000,status:'ready'},
    {id:'i3',item_code:'LGT-001',name:'Moving Head Beam',category:'Lighting',total_stock:12,rented_stock:4,maintenance_stock:0,rental_rate_per_day:150000,status:'ready'},
    {id:'i4',item_code:'LED-001',name:'LED Screen P2.9',category:'Stage & Rigging',total_stock:6,rented_stock:2,maintenance_stock:0,rental_rate_per_day:900000,status:'ready'},
    {id:'i5',item_code:'GEN-001',name:'Genset 100 KVA',category:'Genset/Power',total_stock:3,rented_stock:1,maintenance_stock:1,rental_rate_per_day:850000,status:'ready'}],
    orders:[{id:'o1',order_number:'MR-2026-001',customer_name:'PT Event Nusantara',event_name:'Corporate Summit',start_date:'2026-09-27',end_date:'2026-09-29',total_days:3,total_amount:6150000,deposit_amount:3000000,payment_status:'dp_unearned',order_status:'active_rent',created_at:new Date().toISOString()}],
    orderItems:[{id:'oi1',order_id:'o1',item_id:'i1',qty:3,price_per_day:250000,subtotal:2250000},{id:'oi2',order_id:'o1',item_id:'i4',qty:1,price_per_day:900000,subtotal:2700000}],
    maint:[{id:'m1',item_id:'i2',maintenance_type:'post_event_check',title:'Cek wireless mic',description:'Battery & receiver check',scheduled_date:'2026-09-28',completion_date:null,cost:350000,technician_name:'Andi',status:'in_progress',units:2,created_at:new Date().toISOString()}],
    revenue:[{id:'r1',order_id:'o1',transaction_date:'2026-09-27',amount_recognized:3000000,revenue_type:'unearned_revenue',notes:'DP booking'}],payments:[],refunds:[],rentalAudit:[],maintenanceAudit:[],transactionDateAudit:[]};return this.save(db)}
};
async function apiList(table){if(sb){const rpc={inventory_financial:'list_inventory_financial',rental_orders_financial:'list_rental_orders_financial',rental_order_items_financial:'list_rental_order_items_financial'}[table];if(rpc){const {data,error}=await sb.rpc(rpc);if(error)throw error;return data||[]}const source={inventory_operational:'inventory_operational',rental_orders_operational:'rental_orders_operational',rental_order_items_operational:'rental_order_items_operational'}[table]||table;let query=sb.from(source).select('*');if(!['inventory_operational','rental_order_items','rental_order_items_financial','rental_order_items_operational','revenue_records','accounting_journal_lines','accounting_accounts','accounting_periods'].includes(table))query=query.order(['rental_order_audit_log','maintenance_audit_log'].includes(table)?'occurred_at':'created_at',{ascending:false});const {data,error}=await query;if(error)throw error;return data||[]}const d=DemoDB.load();return table.startsWith('inventory_')?d.items:table.startsWith('rental_orders')?d.orders:table.startsWith('rental_order_items')?d.orderItems:table==='equipment_maintenances'?d.maint:table==='revenue_records'?d.revenue:table==='rental_payments'?d.payments||[]:table==='rental_order_refunds'?d.refunds||[]:table==='rental_order_audit_log'?d.rentalAudit||[]:table==='maintenance_audit_log'?d.maintenanceAudit||[]:table==='rental_transaction_date_audit_log'?d.transactionDateAudit||[]:table==='accounting_accounts'?d.accountingAccounts:table==='accounting_journal_entries'?d.accountingEntries:table==='accounting_journal_lines'?d.accountingLines:['accounting_periods','accounting_period_report_snapshots'].includes(table)?[]:d.profiles}
async function apiInsert(table,row){if(sb){if(table==='inventory_items'){const {data,error}=await sb.rpc('save_inventory_item',{p_id:null,p_item:row});if(error)throw error;return {id:data}}const {data,error}=await sb.from(table).insert(row).select().single();if(error)throw error;return data}const d=DemoDB.load(),map={inventory_items:'items',rental_orders:'orders',rental_order_items:'orderItems',equipment_maintenances:'maint',revenue_records:'revenue'};row.id=row.id||crypto.randomUUID();d[map[table]].push(row);DemoDB.save(d);return row}
async function apiUpdate(table,id,patch){if(sb){if(table==='inventory_items'){const {data,error}=await sb.rpc('save_inventory_item',{p_id:id,p_item:patch});if(error)throw error;return {id:data}}const {data,error}=await sb.from(table).update(patch).eq('id',id).select().single();if(error)throw error;return data}const d=DemoDB.load(),map={inventory_items:'items',rental_orders:'orders',equipment_maintenances:'maint',revenue_records:'revenue'};const a=d[map[table]],x=a.find(v=>v.id===id);if(!x)throw new Error(`${table} record tidak ditemukan`);Object.assign(x,patch);DemoDB.save(d);return x}
async function apiDelete(table,id){if(sb){const {error}=await sb.from(table).delete().eq('id',id);if(error)throw error;return}const d=DemoDB.load(),map={inventory_items:'items',rental_orders:'orders',rental_order_items:'orderItems',equipment_maintenances:'maint',revenue_records:'revenue'};d[map[table]]=d[map[table]].filter(v=>v.id!==id);DemoDB.save(d)}
async function signIn(email,password){if(sb){const {data,error}=await sb.auth.signInWithPassword({email,password});if(error)throw error;return data.session}return {user:{id:'demo',email, user_metadata:{full_name:'MauRent Demo',role:'admin'}}}}
async function signUp(full_name,role,email,password){if(sb){const {data,error}=await sb.auth.signUp({email,password,options:{data:{full_name,role}}});if(error)throw error;return {data}}return {data:{user:{id:'demo',email,user_metadata:{full_name,role}}}}}
async function signOut(){if(sb){const {error}=await sb.auth.signOut();if(error)throw error}}
async function getSession(){if(sb){const {data,error}=await sb.auth.getSession();if(error)throw error;return data.session}return null}
async function getProfile(user){if(!user)return null;if(sb){const {data,error}=await sb.from('users_profile').select('*').eq('id',user.id).maybeSingle();if(error)throw error;return data}return DemoDB.load().profiles[0]}
async function createRental(order,items,idempotencyKey,dateEvidence={}){if(sb){const estimated=dateEvidence.depositEstimated===true;const {data,error}=await sb.rpc(estimated?'create_rental_order_with_date_evidence':'create_rental_order',estimated?{p_order:order,p_items:items,p_idempotency_key:idempotencyKey,p_deposit_date_is_estimated:true,p_deposit_date_estimate_reason:dateEvidence.depositReason}:{p_order:order,p_items:items,p_idempotency_key:idempotencyKey});if(error)throw error;return {id:data}}if(state.profile?.role==='crew_technician'&&order.deposit_amount>0)throw new Error('Nominal DP hanya dapat dicatat Admin atau Finance');if(dateEvidence.depositEstimated&&state.profile?.role!=='admin')throw new Error('Hanya Admin yang dapat menetapkan tanggal DP sebagai estimasi Owner');if(dateEvidence.depositEstimated&&!dateEvidence.depositReason?.trim())throw new Error('Alasan estimasi tanggal DP wajib diisi');if(Number(order.deposit_amount)>0&&(!order.deposit_received_at||order.deposit_received_at>today()||order.deposit_received_at>order.end_date))throw new Error('Tanggal penerimaan DP wajib diisi, tidak di masa depan, dan tidak setelah akhir rental');const d=DemoDB.load(),existing=d.orders.find(x=>x.idempotency_key===idempotencyKey);if(existing)return existing;order.id=crypto.randomUUID();order.idempotency_key=idempotencyKey;d.orders.push(order);items.forEach(x=>d.orderItems.push({...x,id:crypto.randomUUID(),order_id:order.id}));if(order.deposit_amount>0){const revenue={id:crypto.randomUUID(),order_id:order.id,transaction_date:order.deposit_received_at,transaction_date_is_estimated:Boolean(dateEvidence.depositEstimated),transaction_date_estimate_reason:dateEvidence.depositEstimated?dateEvidence.depositReason.trim():null,amount_recognized:order.deposit_amount,revenue_type:'unearned_revenue',notes:'DP / booking deposit'};d.revenue.push(revenue);if(dateEvidence.depositEstimated){d.transactionDateAudit=d.transactionDateAudit||[];d.transactionDateAudit.push({order_id:order.id,source_type:'deposit',source_id:revenue.id,old_transaction_date:order.deposit_received_at,new_transaction_date:order.deposit_received_at,old_is_estimated:false,new_is_estimated:true,reason:dateEvidence.depositReason.trim(),actor_id:state.profile?.id||'demo',created_at:new Date().toISOString()})}DemoDB.postJournal(d,{date:revenue.transaction_date,description:'[DEMO] Uang muka sewa diterima',sourceType:'rental_advance_receipt',sourceId:revenue.id,lines:[{account_code:'1101',debit:order.deposit_amount},{account_code:'2101',credit:order.deposit_amount}]})}DemoDB.save(d);return order}
async function postRentalCompletionPeriodAdjustment(orderId,adjustmentDate,reason){
  if(sb){
    const {data,error}=await sb.rpc('post_rental_completion_period_adjustment',{
      p_order_id:orderId,p_adjustment_date:adjustmentDate,p_reason:reason
    });
    if(error)throw error;
    return data;
  }
  async function requestRentalCompletionPeriodAdjustment(orderId,reason){
    if(!sb)throw new Error('Permintaan koreksi periode rental memerlukan koneksi Supabase');
    if(state.profile?.role!=='admin')throw new Error('Hanya Admin yang dapat mengajukan koreksi periode rental');
    const {data,error}=await sb.rpc('request_rental_completion_period_adjustment',{
      p_order_id:orderId,p_reason:reason
    });
    if(error)throw error;
    return data;
  }
  throw new Error('Koreksi periode tutup memerlukan database Supabase dan tidak tersedia dalam Mode Demo');
}
async function setAccountingPeriodOpen(periodStart,isOpen,reason){
  if(!sb)throw new Error('Pengelolaan periode akuntansi memerlukan database Supabase');
  const {error}=await sb.rpc('set_accounting_period_open',{
    p_period_start:periodStart,p_is_open:isOpen,p_reason:reason
  });
  if(error)throw error;
}
async function publishAccountingPeriod(periodStart,reason){
  if(!sb)throw new Error('Publikasi laporan periode memerlukan database Supabase');
  const {error}=await sb.rpc('publish_accounting_period',{
    p_period_start:periodStart,p_reason:reason
  });
  if(error)throw error;
}
async function updateRentalTransactionDate(sourceType,sourceId,newDate,isEstimated,reason){
  if(!sb)throw new Error('Koreksi tanggal transaksi memerlukan koneksi Supabase');
  if(state.profile?.role!=='admin')throw new Error('Hanya Admin yang dapat mengoreksi tanggal transaksi');
  const {data,error}=await sb.rpc('update_rental_transaction_date',{
    p_source_type:sourceType,
    p_source_id:sourceId,
    p_new_date:newDate,
    p_is_estimated:isEstimated,
    p_reason:reason
  });
  if(error)throw error;
  return data;
}
async function getRentalTransactionDatePolicyVersion(){
  if(!sb)throw new Error('Verifikasi kebijakan tanggal transaksi memerlukan koneksi Supabase');
  const {data,error}=await sb.rpc('rental_transaction_date_policy_version');
  if(error)throw error;
  return data;
}
async function postRentalTransactionDateAdjustment(auditLogId,adjustmentDate,reason){
  if(!sb)throw new Error('Jurnal penyesuaian tanggal memerlukan koneksi Supabase');
  if(state.profile?.role!=='finance')throw new Error('Hanya Finance yang dapat mem-post koreksi yang telah disetujui Finance');
  const {data,error}=await sb.rpc('post_rental_transaction_date_adjustment',{
    p_audit_log_id:auditLogId,
    p_adjustment_date:adjustmentDate,
    p_reason:reason
  });
  if(error)throw error;
  return data;
}
async function approveRentalTransactionDateAdjustment(auditLogId,adjustmentDate,reason){
  if(!sb)throw new Error('Persetujuan koreksi tanggal memerlukan koneksi Supabase');
  if(state.profile?.role!=='finance')throw new Error('Hanya Finance yang dapat menyetujui koreksi periode tertutup');
  const {data,error}=await sb.rpc('approve_rental_transaction_date_adjustment',{
    p_audit_log_id:auditLogId,p_adjustment_date:adjustmentDate,p_reason:reason
  });
  if(error)throw error;
  return data;
}
async function rejectRentalTransactionDateAdjustment(auditLogId,reason){
  if(!sb)throw new Error('Penolakan koreksi tanggal memerlukan koneksi Supabase');
  if(state.profile?.role!=='finance')throw new Error('Hanya Finance yang dapat menolak koreksi periode tertutup');
  const {error}=await sb.rpc('reject_rental_transaction_date_adjustment',{
    p_audit_log_id:auditLogId,p_reason:reason
  });
  if(error)throw error;
}
async function reRequestRentalTransactionDateAdjustment(auditLogId,reason){
  if(!sb)throw new Error('Konfirmasi ulang koreksi tanggal memerlukan koneksi Supabase');
  if(state.profile?.role!=='admin')throw new Error('Hanya Admin yang dapat mengonfirmasi ulang permintaan koreksi lama');
  const {error}=await sb.rpc('re_request_rental_transaction_date_adjustment',{
    p_audit_log_id:auditLogId,p_reason:reason
  });
  if(error)throw error;
}
async function editUnprocessedRentalBooking(orderId,orderChanges,items,reason){
  if(sb){
    const {data,error}=await sb.rpc('edit_unprocessed_rental_booking',{
      p_order_id:orderId,p_order:orderChanges,p_items:items,p_reason:reason
    });
    if(error)throw error;
    return data;
  }
  if(!['admin','finance'].includes(state.profile?.role))throw new Error('Hanya Admin atau Finance yang dapat mengubah booking');
  if(!reason.trim()||reason.length>500)throw new Error('Alasan perubahan wajib diisi (maksimal 500 karakter)');
  const d=DemoDB.load(),existing=d.orders.find(row=>row.id===orderId);
  if(!existing)throw new Error('Rental order tidak ditemukan');
  if(existing.order_status!=='booked'||Number(existing.deposit_amount)!==0)throw new Error('Hanya booking tanpa DP yang dapat diubah');
  const revenue=(d.revenue||[]).filter(row=>row.order_id===orderId),payments=(d.payments||[]).filter(row=>row.order_id===orderId),refunds=(d.refunds||[]).filter(row=>row.order_id===orderId);
  const revenueIds=new Set(revenue.map(row=>row.id));
  if(revenue.length||payments.length||refunds.length||(d.accountingEntries||[]).some(row=>row.source_id===orderId||revenueIds.has(row.source_id)))throw new Error('Transaksi finansial terhubung; rekonsiliasi sebelum mengubah booking');
  const start=orderChanges.start_date,end=orderChanges.end_date;
  if(!start||!end||end<start)throw new Error('Tanggal selesai harus sama atau setelah tanggal mulai');
  if(!orderChanges.customer_name.trim()||!orderChanges.event_name.trim())throw new Error('Nama penyewa dan event wajib diisi');
  if(!Array.isArray(items)||!items.length||new Set(items.map(item=>item.item_id)).size!==items.length)throw new Error('Pilih minimal satu alat berbeda');
  const days=Math.floor((new Date(`${end}T00:00:00`)-new Date(`${start}T00:00:00`))/86400000)+1;
  let total=0;
  const updatedItems=items.map(line=>{
    const item=d.items.find(row=>row.id===line.item_id),qty=Number(line.qty);
    if(!item||!Number.isInteger(qty)||qty<1)throw new Error('Alat atau jumlah unit tidak valid');
    const bookedOverlap=(d.orders||[]).filter(row=>row.id!==orderId&&row.order_status==='booked'&&row.start_date<=end&&row.end_date>=start).reduce((sum,row)=>sum+(d.orderItems||[]).filter(orderLine=>orderLine.order_id===row.id&&orderLine.item_id===item.id).reduce((quantity,orderLine)=>quantity+Number(orderLine.qty),0),0);
    if(item.status==='out_of_service'||Number(item.rented_stock)+bookedOverlap+qty>Number(item.total_stock)-Number(item.maintenance_stock))throw new Error(`Stok ${item.name} tidak cukup untuk tanggal tersebut`);
    const subtotal=Number(item.rental_rate_per_day)*qty*days;total+=subtotal;
    return {id:crypto.randomUUID(),order_id:orderId,item_id:item.id,qty,price_per_day:Number(item.rental_rate_per_day),subtotal};
  });
  const beforeItems=(d.orderItems||[]).filter(row=>row.order_id===orderId).map(({item_id,qty,price_per_day,subtotal})=>({item_id,qty,price_per_day,subtotal}));
  const before={customer_name:existing.customer_name,event_name:existing.event_name,start_date:existing.start_date,end_date:existing.end_date,total_days:existing.total_days,total_amount:existing.total_amount,items:beforeItems};
  Object.assign(existing,{customer_name:orderChanges.customer_name.trim(),event_name:orderChanges.event_name.trim(),start_date:start,end_date:end,total_days:days,total_amount:total,payment_status:'unpaid'});
  d.orderItems=(d.orderItems||[]).filter(row=>row.order_id!==orderId).concat(updatedItems);
  d.rentalAudit||=[];
  const audit={id:crypto.randomUUID(),order_id:existing.id,order_number:existing.order_number,customer_name:existing.customer_name,action:'edit_booking',previous_status:'booked',resulting_status:'booked',total_amount:total,recorded_payments:0,reason:reason.trim(),actor_id:state.profile?.id||'demo',occurred_at:new Date().toISOString(),financial_summary:{before,after:{customer_name:existing.customer_name,event_name:existing.event_name,start_date:start,end_date:end,total_days:days,total_amount:total,items:updatedItems.map(({item_id,qty,price_per_day,subtotal})=>({item_id,qty,price_per_day,subtotal}))},financial_transactions_preserved:true}};
  d.rentalAudit.push(audit);DemoDB.save(d);
  return {order_id:orderId,order_number:existing.order_number,total_days:days,total_amount:total,audit_log_id:audit.id};
}
async function setRentalOrderStatus(orderId,status,overduePenalty=0,damageClaim=0){
  if(sb){
    const {error}=await sb.rpc('set_rental_order_status',{p_order_id:orderId,p_status:status,p_overdue_penalty:overduePenalty,p_damage_claim:damageClaim});
    if(error)throw error;
    return;
  }
  const d=DemoDB.load(),order=d.orders.find(x=>x.id===orderId);
  if(!order)throw new Error('Rental order tidak ditemukan');
  if(order.order_status===status)return;
  if(status==='cancelled'&&order.deposit_amount>0)throw new Error('Selesaikan/refund deposit sebelum membatalkan booking');
  if(state.profile?.role==='crew_technician'&&(order.deposit_amount>0||overduePenalty>0))throw new Error('Nominal DP dan denda hanya dapat dicatat Admin atau Finance');
  const lines=d.orderItems.filter(x=>x.order_id===orderId);
  if(order.order_status==='booked'&&status==='active_rent'){
    for(const line of lines){
      const item=d.items.find(x=>x.id===line.item_id);
      const booked=d.orders.filter(x=>x.id!==orderId&&x.order_status==='booked'&&new Date(x.start_date)<=new Date(order.end_date)&&new Date(x.end_date)>=new Date(order.start_date)).reduce((sum,x)=>sum+d.orderItems.filter(y=>y.order_id===x.id&&y.item_id===line.item_id).reduce((a,y)=>a+y.qty,0),0);
      if(item.rented_stock+item.maintenance_stock+booked+line.qty>item.total_stock)throw new Error(`Stok fisik ${item.name} tidak cukup untuk memulai rental`);
    }
    for(const line of lines)d.items.find(x=>x.id===line.item_id).rented_stock+=line.qty;
  }else if(order.order_status==='active_rent'&&status==='completed'){
    for(const line of lines){
      const item=d.items.find(x=>x.id===line.item_id);
      if(item.rented_stock<line.qty)throw new Error(`Stok ${item.name} perlu direkonsiliasi sebelum check-in`);
    }
    for(const line of lines)d.items.find(x=>x.id===line.item_id).rented_stock-=line.qty;
  }else if(!(order.order_status==='booked'&&status==='cancelled')){
    throw new Error(`Transisi status rental ${order.order_status} ke ${status} tidak valid`);
  }
  order.order_status=status;
  if(status==='completed'){
    order.damage_claim_amount=damageClaim;
    const postingDate=order.end_date;
    const rentalAmount=Number(order.total_amount)||0;
    const advance=d.revenue.filter(x=>x.order_id===orderId&&x.revenue_type==='unearned_revenue').reduce((sum,x)=>sum+Number(x.amount_recognized),0);
    if(advance!==Number(order.deposit_amount||0)||advance>rentalAmount)throw new Error('Data uang muka tidak cocok dengan deposit order; rekonsiliasi dahulu');
    const receivable=rentalAmount-advance;
    if(rentalAmount>0){
      const journalLines=[];
      if(advance>0)journalLines.push({account_code:'2101',debit:advance});
      if(receivable>0)journalLines.push({account_code:'1201',debit:receivable});
      journalLines.push({account_code:'4101',credit:rentalAmount});
      DemoDB.postJournal(d,{date:postingDate,description:'[DEMO] Pendapatan rental selesai',sourceType:'rental_completion',sourceId:orderId,lines:journalLines});
      if(receivable>0){
        d.revenue.push({id:crypto.randomUUID(),order_id:orderId,transaction_date:postingDate,recognition_date:postingDate,amount_recognized:receivable,revenue_type:'earned_revenue',notes:'Rental completion revenue'});
      }
    }
    const completionEntry=d.accountingEntries.find(entry=>entry.source_type==='rental_completion'&&entry.source_id===orderId),receivableAccount=d.accountingAccounts.find(account=>account.account_code==='1201');
    const outstandingReceivable=completionEntry?d.accountingLines.filter(line=>line.journal_entry_id===completionEntry.id&&line.account_id===receivableAccount?.id).reduce((sum,line)=>sum+Number(line.debit)-Number(line.credit),0):0;
    order.payment_status=outstandingReceivable<=0?'fully_paid':Number(order.deposit_amount||0)>0?'partially_paid':'unpaid';
    if(overduePenalty>0){
      const penalty={id:crypto.randomUUID(),order_id:orderId,transaction_date:postingDate,amount_recognized:overduePenalty,revenue_type:'overdue_penalty',notes:'Overdue fee'};
      d.revenue.push(penalty);
      DemoDB.postJournal(d,{date:postingDate,description:'[DEMO] Denda keterlambatan ditetapkan',sourceType:'rental_penalty_assessed',sourceId:penalty.id,lines:[{account_code:'1201',debit:overduePenalty},{account_code:'4201',credit:overduePenalty}]});
    }
  }
  DemoDB.save(d);
}
async function cancelUnpaidRentalOrder(orderId,reason,orderNumberConfirmation){
  if(sb){
    const {error}=await sb.rpc('cancel_unpaid_rental_order',{p_order_id:orderId,p_reason:reason,p_order_number_confirmation:orderNumberConfirmation});
    if(error)throw error;
    return;
  }
  if(!['admin','finance'].includes(state.profile?.role))throw new Error('Hanya Admin atau Finance yang dapat membatalkan booking');
  const d=DemoDB.load(),order=d.orders.find(item=>item.id===orderId);
  if(!order)throw new Error('Rental order tidak ditemukan');
  if(order.order_number!==orderNumberConfirmation.trim())throw new Error('Konfirmasi nomor pesanan tidak cocok');
  if(!reason.trim()||reason.length>500)throw new Error('Alasan pembatalan wajib diisi (maksimal 500 karakter)');
  if(order.order_status!=='booked'||Number(order.deposit_amount)>0||d.revenue.some(row=>row.order_id===orderId)||(d.payments||[]).some(row=>row.order_id===orderId)||d.accountingEntries.some(entry=>entry.source_id===orderId))throw new Error('Booking memiliki status atau dampak finansial yang memerlukan rekonsiliasi');
  order.order_status='cancelled';
  d.rentalAudit||=[];
  d.rentalAudit.push({id:crypto.randomUUID(),order_id:order.id,order_number:order.order_number,customer_name:order.customer_name,action:'cancel',previous_status:'booked',resulting_status:'cancelled',total_amount:Number(order.total_amount),recorded_payments:0,reason:reason.trim(),actor_id:state.profile?.id||'demo',occurred_at:new Date().toISOString(),financial_summary:{released_booking_reservation:true,journal_entries:0}});
  DemoDB.save(d);
}
async function cancelBookedRentalOrder(orderId,reason,orderNumberConfirmation,refundLines){
  if(sb){
    const {data,error}=await sb.rpc('cancel_booked_rental_order',{p_order_id:orderId,p_reason:reason,p_order_number_confirmation:orderNumberConfirmation,p_refund_lines:refundLines});
    if(error)throw error;
    return data;
  }
  if(!['admin','finance'].includes(state.profile?.role))throw new Error('Hanya Admin atau Finance yang dapat membatalkan booking');
  const d=DemoDB.load(),order=d.orders.find(item=>item.id===orderId);
  if(!order)throw new Error('Rental order tidak ditemukan');
  if(order.order_number!==String(orderNumberConfirmation||'').trim())throw new Error('Konfirmasi nomor pesanan tidak cocok');
  if(!reason.trim()||reason.length>500)throw new Error('Alasan pembatalan wajib diisi (maksimal 500 karakter)');
  if(order.order_status!=='booked')throw new Error('Hanya booking yang belum dimulai dapat dibatalkan dengan proses ini');
  if((d.payments||[]).some(row=>row.order_id===orderId))throw new Error('Pembayaran pelunasan memerlukan koreksi akuntansi terpisah');
  const advances=d.revenue.filter(row=>row.order_id===orderId&&row.revenue_type==='unearned_revenue');
  if(d.revenue.some(row=>row.order_id===orderId&&row.revenue_type!=='unearned_revenue'))throw new Error('Revenue selain uang muka perlu direkonsiliasi');
  const advanceTotal=advances.reduce((sum,row)=>sum+Number(row.amount_recognized),0);
  if(advanceTotal!==Number(order.deposit_amount))throw new Error('DP dan Revenue Ledger tidak cocok; rekonsiliasi dahulu');
  if(advances.some(row=>!d.accountingEntries.some(entry=>entry.source_type==='rental_advance_receipt'&&entry.source_id===row.id)))throw new Error('Jurnal penerimaan DP tidak ditemukan; rekonsiliasi dahulu');
  if(d.accountingEntries.some(entry=>(entry.source_id===orderId||advances.some(row=>row.id===entry.source_id))&&!(entry.source_type==='rental_advance_receipt'&&advances.some(row=>row.id===entry.source_id))))throw new Error('Jurnal manual atau tidak dikenal terkait booking');
  let refundTotal=0;
  for(const refund of refundLines){
    const source=advances.find(row=>row.id===refund.revenue_record_id);
    if(!source)throw new Error('Sumber refund bukan DP booking ini');
    const amount=Number(refund.amount),date=refund.refunded_at,method=refund.payment_method;
    const refunded=(d.refunds||[]).filter(row=>row.revenue_record_id===source.id).reduce((sum,row)=>sum+Number(row.amount),0);
    if(!Number.isFinite(amount)||amount<=0||amount>Number(source.amount_recognized)-refunded)throw new Error('Nilai refund melebihi saldo DP yang belum dikembalikan');
    if(!date||date<source.transaction_date||date>today()||!['cash','bank_transfer','qris','other'].includes(method))throw new Error('Tanggal atau metode refund tidak valid');
    if(d.refunds?.some(row=>row.idempotency_key===refund.idempotency_key))throw new Error('Kunci idempotensi refund sudah digunakan');
    if(!d.accountingEntries.some(entry=>entry.source_type==='rental_advance_receipt'&&entry.source_id===source.id))throw new Error('Jurnal DP tidak ditemukan; rekonsiliasi dahulu');
    const record={...refund,id:crypto.randomUUID(),order_id:orderId,amount,recorded_by:state.profile?.id||'demo',created_at:new Date().toISOString()};
    d.refunds||=[];d.refunds.push(record);
    DemoDB.postJournal(d,{date,description:'[DEMO] Pengembalian uang muka rental',sourceType:'rental_advance_refund',sourceId:record.id,lines:[{account_code:'2101',debit:amount},{account_code:'1101',credit:amount}]});
    refundTotal+=amount;
  }
  order.order_status='cancelled';
  const audit={id:crypto.randomUUID(),order_id:order.id,order_number:order.order_number,customer_name:order.customer_name,action:'cancel',previous_status:'booked',resulting_status:'cancelled',total_amount:Number(order.total_amount),recorded_payments:advanceTotal,reason:reason.trim(),actor_id:state.profile?.id||'demo',occurred_at:new Date().toISOString(),financial_summary:{released_booking_reservation:true,refund_records_created:refundLines.length,refund_total:refundTotal,unearned_advance_retained_as_liability:advanceTotal-refundTotal,refund_journals_posted:refundLines.length,inventory_units_released:0}};
  d.rentalAudit||=[];d.rentalAudit.push(audit);DemoDB.save(d);
  return {order_id:order.id,order_number:order.order_number,audit_log_id:audit.id,refund_total:refundTotal,retained_advance:advanceTotal-refundTotal};
}
async function hardDeleteErroneousRentalOrder(orderId,confirmation){
  if(sb){
    const {data,error}=await sb.rpc('hard_delete_erroneous_rental_order',{
      p_order_id:orderId,
      p_reason:confirmation.reason,
      p_order_number_confirmation:confirmation.orderNumber,
      p_confirm_erroneous_test_data:confirmation.testData,
      p_confirm_no_external_cash_movement:confirmation.noCash,
      p_confirm_deposit_test_data:confirmation.depositTestData,
      p_confirm_reports_unpublished:confirmation.reportsUnpublished,
      p_confirm_equipment_returned:confirmation.equipmentReturned
    });
    if(error){
      if(error.code==='PGRST202'||error.code==='42883'){
        throw new Error('Fungsi hard delete Supabase tidak ditemukan atau kontraknya tidak cocok. Pastikan fungsi hard_delete_erroneous_rental_order dengan 8 parameter tersedia dan schema cache API sudah diperbarui. Jika masalah terkait rekonsiliasi DP/jurnal, periksa transaksi terlebih dahulu.');
      }
      throw error;
    }
    return data;
  }
  if(state.profile?.role!=='admin')throw new Error('Hanya Admin yang dapat menghapus data rental');
  if(!confirmation.testData||!confirmation.noCash||!confirmation.reportsUnpublished)throw new Error('Semua konfirmasi penghapusan wajib disetujui');
  if(!confirmation.reason.trim()||confirmation.reason.length>500)throw new Error('Alasan penghapusan wajib diisi (maksimal 500 karakter)');
  if(state.paymentError)throw new Error('Data pembayaran tidak dapat diverifikasi; penghapusan diblokir');
  if(state.refundError)throw new Error('Data refund tidak dapat diverifikasi; penghapusan diblokir');
  if(state.financialError)throw new Error('Jurnal dan Revenue Ledger tidak dapat diverifikasi; penghapusan diblokir');
  if(state.auditError)throw new Error('Audit log tidak dapat diverifikasi; penghapusan diblokir');
  const d=DemoDB.load(),order=d.orders.find(item=>item.id===orderId);
  if(!order)throw new Error('Rental order tidak ditemukan');
  if(order.order_number!==confirmation.orderNumber.trim())throw new Error('Konfirmasi nomor pesanan tidak cocok');
  if(order.order_status==='active_rent'&&!confirmation.equipmentReturned)throw new Error('Konfirmasi bahwa seluruh alat aktif sudah dikembalikan');
  if(Number(order.deposit_amount||0)>0&&!confirmation.depositTestData)throw new Error('Konfirmasi DP sebagai data percobaan wajib disetujui');
  const revenue=d.revenue.filter(row=>row.order_id===orderId),payments=(d.payments||[]).filter(row=>row.order_id===orderId),refunds=(d.refunds||[]).filter(row=>row.order_id===orderId),revenueIds=new Set(revenue.map(row=>row.id)),paymentIds=new Set(payments.map(row=>row.id)),refundIds=new Set(refunds.map(row=>row.id));
  if(payments.length)throw new Error('Pembayaran tercatat dan dilindungi; rekonsiliasi pergerakan kas melalui koreksi akuntansi sebelum penghapusan');
  if(refunds.length)throw new Error('Refund aktual tercatat dan tidak dapat dihapus; lakukan koreksi akuntansi');
  if(revenue.some(row=>row.revenue_type==='overdue_penalty'))throw new Error('Denda keterlambatan memerlukan klasifikasi Admin terautentikasi dan rekonsiliasi jurnal; hard delete demo diblokir');
  const advanceEntries=d.accountingEntries.filter(entry=>entry.source_type==='rental_advance_receipt'&&revenueIds.has(entry.source_id));
  const advanceRevenue=revenue.filter(row=>advanceEntries.some(entry=>entry.source_id===row.id));
  const advanceTotal=advanceRevenue.reduce((sum,row)=>sum+Number(row.amount_recognized),0);
  if(advanceTotal!==Number(order.deposit_amount||0))throw new Error('DP tidak cocok dengan Revenue Ledger dan jurnal penerimaan yang dapat diverifikasi; rekonsiliasi dahulu');
  if(Number(order.deposit_amount||0)>0){
    if(advanceEntries.length!==advanceRevenue.length)throw new Error('Jurnal DP tidak dapat diverifikasi satu per satu; rekonsiliasi dahulu');
    for(const entry of advanceEntries){
      const source=advanceRevenue.find(row=>row.id===entry.source_id),lines=d.accountingLines.filter(line=>line.journal_entry_id===entry.id),codes=lines.map(line=>d.accountingAccounts.find(account=>account.id===line.account_id)?.account_code),amount=Number(source?.amount_recognized);
      if(lines.length!==2||!lines.some((line,index)=>codes[index]==='1101'&&Number(line.debit)===amount&&Number(line.credit)===0)||!lines.some((line,index)=>codes[index]==='2101'&&Number(line.debit)===0&&Number(line.credit)===amount))throw new Error('Jurnal DP tidak cocok dengan Kas/Bank dan Uang Muka; rekonsiliasi dahulu');
      if(!source.is_test||!source.test_classified_by||!source.test_classified_at||!source.test_classification_reason)throw new Error('DP berjurnal harus diklasifikasikan dan diaudit sebelum hard delete');
    }
  }else if(advanceEntries.length)throw new Error('Jurnal DP tercatat tetapi nilai DP order nol; rekonsiliasi dahulu');
  const journalEntries=d.accountingEntries.filter(entry=>(entry.source_type==='rental_completion'&&entry.source_id===orderId)||(entry.source_type==='rental_advance_receipt'&&revenueIds.has(entry.source_id))||(entry.source_type==='rental_payment'&&paymentIds.has(entry.source_id))||(entry.source_type==='rental_advance_refund'&&refundIds.has(entry.source_id)));
  if(journalEntries.some(entry=>entry.source_type==='rental_completion'))throw new Error('Jurnal penyelesaian hanya dapat dihapus setelah klasifikasi dan audit completion terverifikasi');
  if(d.accountingEntries.some(entry=>(entry.source_id===orderId||revenueIds.has(entry.source_id)||paymentIds.has(entry.source_id)||refundIds.has(entry.source_id))&&!journalEntries.includes(entry)))throw new Error('Jurnal manual atau tidak dikenal terkait pesanan; rekonsiliasi terlebih dahulu');
  let inventoryReleased=0;
  if(order.order_status==='active_rent'){
    const rentalLines=d.orderItems.filter(line=>line.order_id===orderId);
    for(const line of rentalLines){const item=d.items.find(row=>row.id===line.item_id);if(!item||item.rented_stock<line.qty)throw new Error('Stok rental perlu direkonsiliasi sebelum dihapus')}
    for(const line of rentalLines){d.items.find(row=>row.id===line.item_id).rented_stock-=line.qty;inventoryReleased+=line.qty}
  }
  const journalIds=new Set(journalEntries.map(entry=>entry.id)),removedLines=d.accountingLines.filter(line=>journalIds.has(line.journal_entry_id)),accountNet={};
  for(const line of removedLines){const account=d.accountingAccounts.find(row=>row.id===line.account_id);if(account)accountNet[account.account_code]=(accountNet[account.account_code]||0)+Number(line.debit)-Number(line.credit)}
  const summary={rental_order_items_deleted:d.orderItems.filter(row=>row.order_id===orderId).length,revenue_records_deleted:revenue.length,revenue_record_total:revenue.reduce((sum,row)=>sum+Number(row.amount_recognized),0),rental_payments_deleted:payments.length,recorded_payment_total:payments.reduce((sum,row)=>sum+Number(row.amount),0),rental_refunds_deleted:refunds.length,refund_total:refunds.reduce((sum,row)=>sum+Number(row.amount),0),advance_records_classified_as_test:advanceRevenue.length,advance_amount_classified_as_test:advanceTotal,journal_entries_deleted:journalEntries.length,journal_lines_deleted:removedLines.length,removed_journal_net_by_account:accountNet,inventory_units_released:inventoryReleased,maintenance_records_preserved:true,inventory_master_preserved:true,accounting_master_and_periods_preserved:true};
  d.rentalAudit||=[];
  const audit={id:crypto.randomUUID(),order_id:order.id,order_number:order.order_number,customer_name:order.customer_name,action:'hard_delete',previous_status:order.order_status,resulting_status:'deleted',total_amount:Number(order.total_amount),recorded_payments:summary.recorded_payment_total,reason:confirmation.reason.trim(),actor_id:state.profile?.id||'demo',occurred_at:new Date().toISOString(),financial_summary:summary};
  d.rentalAudit.push(audit);
  d.accountingLines=d.accountingLines.filter(line=>!journalIds.has(line.journal_entry_id));
  d.accountingEntries=d.accountingEntries.filter(entry=>!journalIds.has(entry.id));
  d.payments=(d.payments||[]).filter(row=>row.order_id!==orderId);
  d.refunds=(d.refunds||[]).filter(row=>row.order_id!==orderId);
  d.revenue=d.revenue.filter(row=>row.order_id!==orderId);
  d.orderItems=d.orderItems.filter(row=>row.order_id!==orderId);
  d.orders=d.orders.filter(row=>row.id!==orderId);
  DemoDB.save(d);
  return {order_id:order.id,order_number:order.order_number,audit_log_id:audit.id,deleted:summary};
}
async function classifyLegacyRentalDepositAsTest(orderId,confirmation){
  if(!sb)throw new Error('Klasifikasi DP legacy memerlukan sesi Supabase terautentikasi');
  const {data,error}=await sb.rpc('classify_legacy_rental_deposit_as_test',{
    p_order_id:orderId,
    p_order_number_confirmation:confirmation.orderNumber,
    p_reason:confirmation.reason,
    p_confirm_erroneous_test_data:confirmation.testData,
    p_confirm_no_external_cash_movement:confirmation.noCash,
    p_confirm_deposit_test_data:confirmation.depositTestData,
    p_confirm_reports_unpublished:confirmation.reportsUnpublished
  });
  if(error)throw error;
  return data;
}
async function classifyLegacyRentalPenaltyAsTest(orderId,confirmation){
  if(!sb)throw new Error('Klasifikasi denda legacy memerlukan sesi Supabase terautentikasi');
  const {data,error}=await sb.rpc('classify_legacy_rental_penalty_as_test',{
    p_order_id:orderId,
    p_order_number_confirmation:confirmation.orderNumber,
    p_reason:confirmation.reason,
    p_confirm_erroneous_test_data:confirmation.testData,
    p_confirm_no_external_cash_movement:confirmation.noCash,
    p_confirm_reports_unpublished:confirmation.reportsUnpublished
  });
  if(error)throw error;
  return data;
}
async function classifyLegacyAdvanceJournalsAsTest(orderId,confirmation){
  if(!sb)throw new Error('Klasifikasi jurnal DP memerlukan sesi Supabase terautentikasi');
  const {data,error}=await sb.rpc('classify_legacy_advance_journals_as_test',{
    p_order_id:orderId,
    p_order_number_confirmation:confirmation.orderNumber,
    p_reason:confirmation.reason,
    p_confirm_erroneous_test_data:confirmation.testData,
    p_confirm_no_external_cash_movement:confirmation.noCash,
    p_confirm_deposit_test_data:confirmation.depositTestData,
    p_confirm_reports_unpublished:confirmation.reportsUnpublished
  });
  if(error)throw error;
  return data;
}
async function classifyRentalCompletionAsTest(orderId,confirmation){
  if(!sb)throw new Error('Klasifikasi jurnal penyelesaian memerlukan sesi Supabase terautentikasi');
  const {data,error}=await sb.rpc('classify_rental_completion_as_test',{
    p_order_id:orderId,
    p_order_number_confirmation:confirmation.orderNumber,
    p_reason:confirmation.reason,
    p_confirm_erroneous_test_data:confirmation.testData,
    p_confirm_no_external_cash_movement:confirmation.noCash,
    p_confirm_reports_unpublished:confirmation.reportsUnpublished
  });
  if(error)throw error;
  return data;
}
async function createMaintenanceTicket(ticket){if(sb){const {data,error}=await sb.rpc('create_maintenance_ticket',{p_maintenance:ticket});if(error)throw error;return data}return apiInsert('equipment_maintenances',{...ticket,status:'scheduled'})}
async function recognizeUnearnedRevenue(id){
  if(sb){const {error}=await sb.rpc('recognize_unearned_revenue',{p_id:id});if(error)throw error;return}
  const d=DemoDB.load(),revenue=d.revenue.find(x=>x.id===id);
  if(!revenue||revenue.revenue_type!=='unearned_revenue')throw new Error('Unearned revenue tidak ditemukan atau sudah diakui');
  const order=d.orders.find(x=>x.id===revenue.order_id);
  if(order?.order_status!=='completed')throw new Error('Rental harus selesai sebelum pendapatan dapat diakui');
  if(!d.accountingEntries.some(x=>x.source_type==='rental_completion'&&x.source_id===order.id))throw new Error('Pendapatan historis perlu direkonsiliasi sebelum diakui');
  const advances=d.revenue.filter(x=>x.order_id===order.id&&x.revenue_type==='unearned_revenue').reduce((sum,x)=>sum+Number(x.amount_recognized),0);
  if(advances>Number(order.total_amount))throw new Error('Saldo uang muka melebihi pendapatan rental; rekonsiliasi terlebih dahulu');
  revenue.revenue_type='earned_revenue';
  revenue.recognition_date=order.end_date;
  DemoDB.save(d);
}
async function recordRentalPayment(payment,idempotencyKey,dateEvidence={}){
  if(sb){
    const estimated=dateEvidence.paymentEstimated===true;
    const {data,error}=await sb.rpc(estimated?'record_rental_payment_with_date_evidence':'record_rental_payment',estimated?{
      p_order_id:payment.order_id,
      p_paid_at:payment.paid_at,
      p_amount:payment.amount,
      p_payment_method:payment.payment_method,
      p_reference:payment.reference||null,
      p_notes:payment.notes||null,
      p_idempotency_key:idempotencyKey,
      p_paid_at_is_estimated:true,
      p_paid_at_estimate_reason:dateEvidence.paymentReason
    }:{
      p_order_id:payment.order_id,
      p_paid_at:payment.paid_at,
      p_amount:payment.amount,
      p_payment_method:payment.payment_method,
      p_reference:payment.reference||null,
      p_notes:payment.notes||null,
      p_idempotency_key:idempotencyKey
    });
    if(error)throw error;
    return data;
  }
  if(!['admin','finance'].includes(state.profile?.role))throw new Error('Hanya Admin atau Finance yang dapat mencatat pembayaran');
  if(dateEvidence.paymentEstimated&&state.profile?.role!=='admin')throw new Error('Hanya Admin yang dapat menetapkan tanggal pelunasan sebagai estimasi Owner');
  if(dateEvidence.paymentEstimated&&!dateEvidence.paymentReason?.trim())throw new Error('Alasan estimasi tanggal pelunasan wajib diisi');
  const d=DemoDB.load(),order=d.orders.find(x=>x.id===payment.order_id);
  if(!order||order.order_status!=='completed')throw new Error('Pembayaran pelunasan hanya dapat dicatat untuk rental yang sudah selesai');
  const entry=d.accountingEntries.find(x=>x.source_type==='rental_completion'&&x.source_id===order.id);
  if(!entry)throw new Error('Jurnal penyelesaian rental belum tersedia; rekonsiliasi terlebih dahulu');
  const receivableAccount=d.accountingAccounts.find(x=>x.account_code==='1201');
  const originalReceivable=d.accountingLines.filter(line=>line.journal_entry_id===entry.id&&line.account_id===receivableAccount?.id).reduce((sum,line)=>sum+Number(line.debit)-Number(line.credit),0);
  const paid=d.payments||[];
  const existing=paid.find(x=>x.idempotency_key===idempotencyKey);
  if(existing){
    if(existing.order_id!==payment.order_id||existing.paid_at!==payment.paid_at||Number(existing.amount)!==Number(payment.amount)||existing.payment_method!==payment.payment_method||existing.reference!==(payment.reference||'')||existing.notes!==(payment.notes||''))throw new Error('Kunci idempotensi sudah digunakan untuk pembayaran berbeda');
    return existing.id;
  }
  const remaining=originalReceivable-paid.filter(x=>x.order_id===order.id&&!x.is_test).reduce((sum,x)=>sum+Number(x.amount),0);
  if(Number(payment.amount)<=0||Number(payment.amount)>remaining)throw new Error(`Pembayaran harus lebih dari 0 dan tidak melebihi sisa piutang ${remaining}`);
  if(payment.paid_at<entry.entry_date)throw new Error('Tanggal pembayaran tidak boleh sebelum tanggal rental selesai');
  if(!['cash','bank_transfer','qris','other'].includes(payment.payment_method))throw new Error('Metode pembayaran tidak valid');
  const row={...payment,id:crypto.randomUUID(),amount:Number(payment.amount),is_test:false,paid_at_is_estimated:Boolean(dateEvidence.paymentEstimated),paid_at_estimate_reason:dateEvidence.paymentEstimated?dateEvidence.paymentReason.trim():null,idempotency_key:idempotencyKey,created_at:new Date().toISOString()};
  paid.push(row);d.payments=paid;
  if(dateEvidence.paymentEstimated){d.transactionDateAudit=d.transactionDateAudit||[];d.transactionDateAudit.push({order_id:order.id,source_type:'settlement',source_id:row.id,old_transaction_date:row.paid_at,new_transaction_date:row.paid_at,old_is_estimated:false,new_is_estimated:true,reason:dateEvidence.paymentReason.trim(),actor_id:state.profile?.id||'demo',created_at:row.created_at})}
  DemoDB.postJournal(d,{date:row.paid_at,description:'[DEMO] Pembayaran piutang rental',sourceType:'rental_payment',sourceId:row.id,lines:[{account_code:'1101',debit:row.amount},{account_code:'1201',credit:row.amount}]});
  const settled=paid.filter(x=>x.order_id===order.id&&!x.is_test).reduce((sum,x)=>sum+Number(x.amount),0);
  order.payment_status=settled>=originalReceivable?'fully_paid':settled>0||Number(order.deposit_amount||0)>0?'partially_paid':'unpaid';
  DemoDB.save(d);
  return row.id;
}
async function setMaintenanceStatus(m,status,completionDate=null,dateEvidence={}){
  if(sb){
    const estimated=dateEvidence.estimated===true;
    const {error}=await sb.rpc('set_maintenance_status',{
      p_id:m.id,p_status:status,p_completion_date:completionDate,
      p_completion_date_is_estimated:estimated,
      p_completion_date_estimate_reason:estimated?dateEvidence.reason:null
    });
    if(error)throw error;
    return;
  }
  const d=DemoDB.load(),mm=d.maint.find(x=>x.id===m.id),it=d.items.find(x=>x.id===m.item_id);
  if(!mm||!it)throw new Error('Tiket maintenance atau inventory tidak ditemukan');
  if(status==='cancelled')throw new Error('Gunakan aksi Batalkan agar alasan dan audit tercatat');
  const now=new Date(),today=`${now.getFullYear()}-${String(now.getMonth()+1).padStart(2,'0')}-${String(now.getDate()).padStart(2,'0')}`;
  if(status==='completed'&&(!completionDate||completionDate>today))throw new Error('Tanggal selesai wajib diisi dan tidak boleh di masa depan');
  if(mm.status===status)return;
  if(['completed','cancelled'].includes(mm.status))throw new Error('Tiket completed/cancelled tidak dapat dibuka kembali');
  const delta=mm.status==='in_progress'&&status!=='in_progress'?-(mm.units||1):status==='in_progress'&&mm.status!=='in_progress'?(mm.units||1):0;
  if(delta>0&&it.rented_stock+it.maintenance_stock+delta>it.total_stock)throw new Error('Unit maintenance melebihi stok tersedia');
  if(delta<0&&it.maintenance_stock<Math.abs(delta))throw new Error(`Stok maintenance ${it.name} perlu direkonsiliasi`);
  mm.status=status;
  mm.completion_date=status==='completed'?completionDate:null;
  it.maintenance_stock+=delta;
  it.status=it.maintenance_stock>=it.total_stock&&it.total_stock>0?'maintenance':'ready';
  if(status==='completed'&&Number(mm.cost)>0){
    DemoDB.postJournal(d,{date:mm.completion_date,description:'[DEMO] Biaya maintenance selesai',sourceType:'maintenance_completion',sourceId:mm.id,lines:[{account_code:'5101',debit:Number(mm.cost)},{account_code:'2201',credit:Number(mm.cost)}]});
  }
  DemoDB.save(d);
}
async function cancelMaintenanceTicket(maintenanceId,reason,maintenanceIdConfirmation=maintenanceId){
  if(sb){
    const {error}=await sb.rpc('cancel_maintenance_ticket',{p_id:maintenanceId,p_reason:reason,p_maintenance_id_confirmation:maintenanceIdConfirmation});
    if(error)throw error;
    return;
  }
  if(!['admin','crew_technician'].includes(state.profile?.role))throw new Error('Akses pembatalan maintenance tidak diizinkan');
  const d=DemoDB.load(),ticket=d.maint.find(row=>row.id===maintenanceId),item=ticket&&d.items.find(row=>row.id===ticket.item_id);
  if(!ticket||!item)throw new Error('Tiket maintenance atau inventory tidak ditemukan');
  if(ticket.id!==String(maintenanceIdConfirmation||'').trim())throw new Error('Konfirmasi ID maintenance tidak cocok');
  if(!reason.trim()||reason.length>500)throw new Error('Alasan pembatalan wajib diisi (maksimal 500 karakter)');
  if(!['scheduled','in_progress','completed'].includes(ticket.status))throw new Error('Tiket maintenance ini tidak dapat dibatalkan');
  if(ticket.status==='in_progress'&&item.maintenance_stock<Number(ticket.units||1))throw new Error('Stok maintenance perlu direkonsiliasi sebelum pembatalan');
  const previousStatus=ticket.status;
  if(previousStatus==='in_progress')item.maintenance_stock-=Number(ticket.units||1);
  ticket.status='cancelled';
  d.maintenanceAudit||=[];
  d.maintenanceAudit.push({id:crypto.randomUUID(),maintenance_id:ticket.id,item_name:item.name,maintenance_type:ticket.maintenance_type,title:ticket.title,action:'cancel',previous_status:previousStatus,resulting_status:'cancelled',cost:Number(ticket.cost)||0,reason:reason.trim(),actor_id:state.profile?.id||'demo',occurred_at:new Date().toISOString(),financial_summary:{journal_entries:0,inventory_units_released:previousStatus==='in_progress'?Number(ticket.units||1):0,cost_preserved:true}});
  DemoDB.save(d);
}
async function hardDeleteErroneousMaintenanceTicket(maintenanceId,confirmation){
  if(sb){
    const {data,error}=await sb.rpc('hard_delete_erroneous_maintenance_ticket',{
      p_id:maintenanceId,
      p_reason:confirmation.reason,
      p_maintenance_id_confirmation:confirmation.maintenanceId,
      p_confirm_erroneous_test_data:confirmation.testData,
      p_confirm_no_actual_cost_or_payable:confirmation.noActualCostOrPayable,
      p_confirm_no_external_cash_movement:confirmation.noCash,
      p_confirm_reports_unpublished:confirmation.reportsUnpublished
    });
    if(error)throw error;
    return data;
  }
  if(state.profile?.role!=='admin')throw new Error('Hanya Admin yang dapat menghapus data maintenance');
  if(!confirmation.testData||!confirmation.noActualCostOrPayable||!confirmation.noCash||!confirmation.reportsUnpublished)throw new Error('Semua konfirmasi penghapusan wajib disetujui');
  if(!confirmation.reason.trim()||confirmation.reason.length>500)throw new Error('Alasan penghapusan wajib diisi (maksimal 500 karakter)');
  const d=DemoDB.load(),ticket=d.maint.find(row=>row.id===maintenanceId);
  if(!ticket)throw new Error('Tiket maintenance tidak ditemukan');
  if(ticket.id!==confirmation.maintenanceId.trim())throw new Error('Konfirmasi ID maintenance tidak cocok');
  const item=d.items.find(row=>row.id===ticket.item_id);
  if(!item)throw new Error('Inventory terkait tiket tidak ditemukan');
  if(ticket.status==='in_progress'&&item.maintenance_stock<Number(ticket.units||1))throw new Error('Stok maintenance perlu direkonsiliasi sebelum dihapus');
  const related=d.accountingEntries.filter(entry=>entry.source_id===ticket.id),journalEntries=related.filter(entry=>entry.source_type==='maintenance_completion');
  if(related.some(entry=>!journalEntries.includes(entry)))throw new Error('Jurnal manual atau tidak dikenal terkait tiket; rekonsiliasi terlebih dahulu');
  const journalIds=new Set(journalEntries.map(entry=>entry.id)),removedLines=d.accountingLines.filter(line=>journalIds.has(line.journal_entry_id)),accountNet={};
  for(const line of removedLines){const account=d.accountingAccounts.find(row=>row.id===line.account_id);if(account)accountNet[account.account_code]=(accountNet[account.account_code]||0)+Number(line.debit)-Number(line.credit)}
  const inventoryReleased=ticket.status==='in_progress'?Number(ticket.units||1):0;
  const summary={maintenance_ticket_deleted:true,journal_entries_deleted:journalEntries.length,journal_lines_deleted:removedLines.length,removed_journal_net_by_account:accountNet,inventory_units_released:inventoryReleased,inventory_master_preserved:true};
  if(inventoryReleased)item.maintenance_stock-=inventoryReleased;
  d.maintenanceAudit||=[];
  const audit={id:crypto.randomUUID(),maintenance_id:ticket.id,item_name:item.name,maintenance_type:ticket.maintenance_type,title:ticket.title,action:'hard_delete',previous_status:ticket.status,resulting_status:'deleted',cost:Number(ticket.cost)||0,reason:confirmation.reason.trim(),actor_id:state.profile?.id||'demo',occurred_at:new Date().toISOString(),financial_summary:summary};
  d.maintenanceAudit.push(audit);
  d.accountingLines=d.accountingLines.filter(line=>!journalIds.has(line.journal_entry_id));
  d.accountingEntries=d.accountingEntries.filter(entry=>!journalIds.has(entry.id));
  d.maint=d.maint.filter(row=>row.id!==ticket.id);
  DemoDB.save(d);
  return {maintenance_id:ticket.id,audit_log_id:audit.id,deleted:summary};
}
