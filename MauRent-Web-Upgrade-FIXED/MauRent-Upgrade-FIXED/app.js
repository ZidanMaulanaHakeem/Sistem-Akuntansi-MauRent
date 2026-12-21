let state={session:null,profile:null,page:'dashboard',items:[],orders:[],orderItems:[],maint:[],maintenanceAudit:[],revenue:[],rentalPayments:[],rentalRefunds:[],rentalOrderAudit:[],recognitionAdjustments:[],recognitionAdjustmentError:null,dateAdjustments:[],dateAdjustmentError:null,transactionDateAdjustments:[],transactionDateAdjustmentError:null,transactionDateAudit:[],transactionDateAuditError:null,transactionDatePolicyReady:false,transactionDatePolicyError:null,accountingPeriods:[],accountingPeriodAudit:[],accountingPeriodError:null,accountingPeriodAuditError:null,periodReportSnapshots:[],periodReportSnapshotError:null,accounts:[],journalEntries:[],journalLines:[],financialError:null,paymentError:null,refundError:null,auditError:null,maintenanceAuditError:null,deletionDataVerified:false,hardDeleteInProgress:false,reportType:'income',reportBasis:'adjusted',reportStart:'',reportEnd:'',dashboardPreset:'12months',dashboardStart:'',dashboardEnd:'',dashboardYear:'',dashboardCharts:[],productAnalyticsSort:'transactions',productAnalyticsDirection:'desc',loginMode:'login'};
const $=s=>document.querySelector(s), $$=s=>[...document.querySelectorAll(s)];
const money=n=>'Rp '+Number(n||0).toLocaleString('id-ID');
const escapeHtml=value=>String(value??'').replace(/[&<>"']/g,char=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[char]));
const fmtDate=d=>d?new Date(d+'T00:00:00').toLocaleDateString('id-ID',{day:'2-digit',month:'short',year:'numeric'}):'-';
const fmtTimestamp=value=>{if(!value)return '-';const date=new Date(value);return Number.isNaN(date.getTime())?'-':date.toLocaleString('id-ID',{dateStyle:'medium',timeStyle:'short'})};
const today=()=>localDate(new Date());
function localDate(date){return `${date.getFullYear()}-${String(date.getMonth()+1).padStart(2,'0')}-${String(date.getDate()).padStart(2,'0')}`}
const isRentalDepositRecord=record=>['dp / booking deposit','booking deposit','uang muka sewa diterima','dp booking'].includes(String(record?.notes||'').trim().toLowerCase());
function rentalRecognitionDate(record){
  if(record?.revenue_type!=='earned_revenue')return record?.recognition_date||null;
  return state.orders.find(order=>order.id===record.order_id)?.end_date||record.recognition_date||null;
}
function effectiveTransactionDate(sourceType,sourceId,currentDate,adjusted=true){
  const journalSourceType={
    deposit:'rental_advance_receipt',
    penalty:'rental_penalty_assessed',
    settlement:'rental_payment',
    refund:'rental_advance_refund',
    maintenance:'maintenance_completion'
  }[sourceType]||sourceType;
  const queues=state.transactionDateAdjustments
    .filter(row=>row.source_type===journalSourceType&&row.source_id===sourceId)
    .map(queue=>({queue,audit:state.transactionDateAudit.find(row=>row.id===queue.audit_log_id)}))
    .filter(row=>row.audit)
    .sort((a,b)=>String(a.audit.created_at||'').localeCompare(String(b.audit.created_at||'')));
  const hasQueue=state.transactionDateAdjustments.some(row=>
    row.source_type===journalSourceType&&row.source_id===sourceId
  );
  if((state.transactionDateAdjustmentError||state.transactionDateAuditError)&&hasQueue&&!queues.length)return null;
  if(!queues.length)return state.transactionDateAdjustments.some(row=>
    row.source_type===journalSourceType&&row.source_id===sourceId
  )?null:currentDate;
  if(!adjusted)return queues[0].audit.old_transaction_date||null;
  const latest=queues[queues.length-1];
  if(latest.queue.status==='posted')
    return latest.audit.new_transaction_date||null;
  if(latest.queue.status==='legacy_posted')return null;
  return latest.audit.old_transaction_date||null;
}
function rentalCashTransactions(adjusted=true){
  return [
    ...state.revenue.filter(record=>isRentalDepositRecord(record)).map(record=>({date:effectiveTransactionDate('deposit',record.id,record.transaction_date,adjusted),orderId:record.order_id,type:'DP',amount:Number(record.amount_recognized||0),isTest:Boolean(record.is_test),isEstimated:Boolean(record.transaction_date_is_estimated)})),
    ...state.rentalPayments.map(payment=>({date:effectiveTransactionDate('settlement',payment.id,payment.paid_at,adjusted),orderId:payment.order_id,type:'Pelunasan',amount:Number(payment.amount||0),isTest:Boolean(payment.is_test),isEstimated:Boolean(payment.paid_at_is_estimated)})),
    ...state.rentalRefunds.map(refund=>({date:effectiveTransactionDate('refund',refund.id,refund.refunded_at,adjusted),orderId:refund.order_id,type:'Refund',amount:Number(refund.amount||0),isTest:false,isEstimated:Boolean(refund.refunded_at_is_estimated)}))
  ].filter(row=>row.date).sort((a,b)=>a.date.localeCompare(b.date));
}
function dashboardRange(){
  const now=new Date(),end=localDate(now);
  if(state.dashboardPreset==='custom')return {start:state.dashboardStart,end:state.dashboardEnd};
  if(state.dashboardPreset==='month')return {start:localDate(new Date(now.getFullYear(),now.getMonth(),1)),end};
  if(state.dashboardPreset==='year'){
    const year=state.dashboardYear?Number(state.dashboardYear):now.getFullYear();
    return {start:`${year}-01-01`,end:`${year}-12-31`};
  }
  if(state.dashboardPreset==='7days')return {start:localDate(new Date(now.getFullYear(),now.getMonth(),now.getDate()-6)),end};
  if(state.dashboardPreset==='30days')return {start:localDate(new Date(now.getFullYear(),now.getMonth(),now.getDate()-29)),end};
  const months=state.dashboardPreset==='3months'?3:state.dashboardPreset==='6months'?6:12;
  return {start:localDate(new Date(now.getFullYear(),now.getMonth()-months+1,1)),end};
}
function dashboardBuckets(start,end){
  if(!start||!end||start>end)return [];
  const startDate=new Date(`${start}T00:00:00`),endDate=new Date(`${end}T00:00:00`);
  const dayBuckets=(endDate-startDate)/86400000<35,buckets=[];
  if(dayBuckets){
    for(let date=new Date(startDate);date<=endDate;date.setDate(date.getDate()+1)){
      const key=localDate(date);
      buckets.push({key,label:new Intl.DateTimeFormat('id-ID',{day:'numeric',month:'short'}).format(date)});
    }
  }else{
    const [startYear,startMonth]=start.split('-').map(Number),[endYear,endMonth]=end.split('-').map(Number);
    for(let year=startYear,month=startMonth;year<endYear||(year===endYear&&month<=endMonth);){
      const key=`${year}-${String(month).padStart(2,'0')}`;
      buckets.push({key,label:new Intl.DateTimeFormat('id-ID',{month:'short',year:'2-digit'}).format(new Date(year,month-1,1))});
      month++;
      if(month===13){year++;month=1}
    }
  }
  return buckets;
}
function dashboardRangeChanged(preset){
  state.dashboardPreset=preset;
  if(preset==='custom'){
    const now=new Date();
    state.dashboardStart ||= localDate(new Date(now.getFullYear(),now.getMonth()-11,1));
    state.dashboardEnd ||= localDate(now);
  }
  renderDashboard();
  renderRevenue();
}
function applyDashboardRange(){
  applyDashboardRangeValues($('#dashboardStart').value,$('#dashboardEnd').value);
}
function applyRevenueRange(){
  applyDashboardRangeValues($('#revenueStart').value,$('#revenueEnd').value);
}
function applyDashboardRangeValues(start,end){
  if(!start||!end||start>end){toast('Rentang tanggal dashboard tidak valid');return}
  state.dashboardStart=start;state.dashboardEnd=end;renderDashboard();renderRevenue();
}
function sortProductRentalAnalytics(key){
  if(!['units','transactions','revenue'].includes(key))return;
  if(state.productAnalyticsSort===key)state.productAnalyticsDirection=state.productAnalyticsDirection==='desc'?'asc':'desc';
  else{state.productAnalyticsSort=key;state.productAnalyticsDirection='desc'}
  renderDashboard();
}
function destroyDashboardCharts(){
  state.dashboardCharts.forEach(chart=>chart.destroy());
  state.dashboardCharts=[];
}
const uid=()=>crypto.randomUUID();
function toast(msg,duration=2800){const x=document.createElement('div');x.className='fixed right-5 bottom-5 z-[200] panel px-4 py-3 text-sm';x.textContent=msg;document.body.appendChild(x);setTimeout(()=>x.remove(),duration)}
function badge(s){const m={ready:['Ready','badge-green'],maintenance:['Maintenance','badge-amber'],out_of_service:['Out of Service','badge-red'],booked:['Booked','badge-indigo'],active_rent:['Active Rent','badge-blue'],completed:['Completed','badge-green'],cancelled:['Cancelled','badge-red'],scheduled:['Scheduled','badge-amber'],in_progress:['In Progress','badge-blue'],dp_unearned:['DP / Belum Lunas','badge-amber'],partially_paid:['Dibayar Sebagian','badge-amber'],unpaid:['Belum Dibayar','badge-red'],fully_paid:['Lunas','badge-green'],unearned_revenue:['Unearned Revenue','badge-amber'],earned_revenue:['Earned Revenue','badge-green'],overdue_penalty:['Overdue Penalty','badge-red']};const [t,c]=m[s]||[s,'badge-indigo'];return `<span class="badge ${c}">${t}</span>`}
const canViewRevenue=()=>['admin','finance'].includes(state.profile?.role);
const canManageInventory=()=>state.profile?.role==='admin';
const canManageMaintenance=()=>['admin','crew_technician'].includes(state.profile?.role);
function rentalContractOutstanding(order){const payments=state.rentalPayments.filter(payment=>payment.order_id===order.id&&!payment.is_test).reduce((sum,payment)=>sum+Number(payment.amount),0);return Math.max(0,Number(order.total_amount)-Number(order.deposit_amount)-payments)}
function amountToMinorUnits(value){
  if(typeof value==='number'&&!Number.isFinite(value))return null;
  const match=String(value??'').trim().match(/^([+-]?)(\d+)(?:\.(\d{1,2}))?$/);
  if(!match)return null;
  const amount=BigInt(match[2])*100n+BigInt((match[3]||'').padEnd(2,'0')||'0');
  return match[1]==='-'?-amount:amount;
}
async function apiListComplete(table){
  if(!sb)return apiList(table);
  const rpc={inventory_financial:'list_inventory_financial',rental_orders_financial:'list_rental_orders_financial',rental_order_items_financial:'list_rental_order_items_financial'}[table];
  const source={inventory_operational:'inventory_operational',rental_orders_operational:'rental_orders_operational',rental_order_items_operational:'rental_order_items_operational'}[table]||table;
  const pageSize=250,rows=[],seenIds=new Set();
  let offset=0,expectedCount=null;
  while(expectedCount===null||offset<expectedCount){
    let query=rpc?sb.rpc(rpc,{}, {count:'exact'}):sb.from(source).select('*',{count:'exact'});
    query=query.order('id',{ascending:true}).range(offset,offset+pageSize-1);
    const {data,error,count}=await query;
    if(error)throw error;
    if(!Array.isArray(data)||!Number.isInteger(count)||count<0)throw new Error(`Kelengkapan data ${table} tidak dapat diverifikasi`);
    if(expectedCount===null)expectedCount=count;
    else if(count!==expectedCount)throw new Error(`Jumlah data ${table} berubah saat verifikasi; muat ulang sebelum hard delete`);
    if(data.length===0&&offset<expectedCount)throw new Error(`Data ${table} terpotong saat verifikasi`);
    for(const row of data){
      if(!row||row.id==null||seenIds.has(String(row.id)))throw new Error(`Halaman data ${table} tidak konsisten`);
      seenIds.add(String(row.id));
      rows.push(row);
    }
    offset+=data.length;
  }
  if(rows.length!==expectedCount)throw new Error(`Data ${table} tidak termuat lengkap`);
  return rows;
}
function canHardDeleteRental(){
  return state.profile?.role==='admin'
    &&state.deletionDataVerified
    &&!state.paymentError&&!state.refundError&&!state.financialError&&!state.auditError
    &&!state.recognitionAdjustmentError&&!state.dateAdjustmentError
    &&[state.orders,state.revenue,state.rentalPayments,state.rentalRefunds,state.accounts,state.journalEntries,state.journalLines,state.rentalOrderAudit,state.recognitionAdjustments,state.dateAdjustments].every(Array.isArray);
}
async function load(){
  try{
    state.deletionDataVerified=false;
    const financialAccess=canViewRevenue();
    [state.items,state.orders,state.orderItems,state.maint]=await Promise.all([
      apiListComplete('inventory_operational'),
      apiListComplete('rental_orders_operational'),
      apiListComplete('rental_order_items_operational'),
      apiListComplete('equipment_maintenances')
    ]);
    state.financialError=null;state.paymentError=null;state.refundError=null;state.auditError=null;state.maintenanceAuditError=null;state.maintenanceAudit=[];
    state.revenue=[];state.rentalPayments=[];state.rentalRefunds=[];state.rentalOrderAudit=[];state.recognitionAdjustments=[];state.recognitionAdjustmentError=null;state.dateAdjustments=[];state.dateAdjustmentError=null;state.transactionDateAdjustments=[];state.transactionDateAdjustmentError=null;state.transactionDateAudit=[];state.transactionDateAuditError=null;state.transactionDatePolicyReady=false;state.transactionDatePolicyError=null;state.accountingPeriods=[];state.accountingPeriodAudit=[];state.accountingPeriodError=null;state.accountingPeriodAuditError=null;state.periodReportSnapshots=[];state.periodReportSnapshotError=null;state.accounts=[];state.journalEntries=[];state.journalLines=[];
    if(financialAccess){
      try{
        [state.items,state.orders,state.orderItems,state.revenue,state.accounts,state.journalEntries,state.journalLines]=await Promise.all([
          apiListComplete('inventory_financial'),
          apiListComplete('rental_orders_financial'),
          apiListComplete('rental_order_items_financial'),
          apiListComplete('revenue_records'),
          apiListComplete('accounting_accounts'),
          apiListComplete('accounting_journal_entries'),
          apiListComplete('accounting_journal_lines')
        ]);
        try{
          state.rentalPayments=await apiListComplete('rental_payments');
        }catch(error){
          state.rentalPayments=[];state.paymentError=error;
        }
        try{
          state.rentalRefunds=await apiListComplete('rental_order_refunds');
        }catch(error){
          state.rentalRefunds=[];state.refundError=error;
        }
        try{
          state.recognitionAdjustments=await apiListComplete('rental_recognition_adjustment_queue');
        }catch(error){
          state.recognitionAdjustments=[];state.recognitionAdjustmentError=error;
        }
        try{
          state.dateAdjustments=await apiListComplete('rental_accounting_date_adjustments');
        }catch(error){
          state.dateAdjustments=[];state.dateAdjustmentError=error;
        }
        try{
          state.transactionDateAdjustments=await apiListComplete('rental_transaction_date_adjustment_queue');
        }catch(error){
          state.transactionDateAdjustments=[];state.transactionDateAdjustmentError=error;
        }
        try{
          state.accountingPeriods=await apiListComplete('accounting_periods');
        }catch(error){
          state.accountingPeriods=[];state.accountingPeriodError=error;
        }
        try{
          state.accountingPeriodAudit=await apiListComplete('accounting_period_audit_log');
        }catch(error){
          state.accountingPeriodAudit=[];state.accountingPeriodAuditError=error;
        }
        try{
          state.periodReportSnapshots=await apiListComplete('accounting_period_report_snapshots');
        }catch(error){
          state.periodReportSnapshots=[];state.periodReportSnapshotError=error;
        }
        try{
          state.transactionDateAudit=await apiListComplete('rental_transaction_date_audit_log');
        }catch(error){
          state.transactionDateAudit=[];state.transactionDateAuditError=error;
        }
        if(state.profile?.role==='admin'&&sb){
          try{
            const version=await getRentalTransactionDatePolicyVersion();
            if(version!=='general-v3')throw new Error('Backend belum mengiklankan kebijakan tanggal transaksi, persetujuan, dan laporan tersesuaikan yang didukung');
            state.transactionDatePolicyReady=true;
          }catch(error){
            state.transactionDatePolicyError=error;
          }
        }
        if(state.profile?.role==='admin'){
          try{
            state.rentalOrderAudit=await apiListComplete('rental_order_audit_log');
          }catch(error){
            state.rentalOrderAudit=[];state.auditError=error;
          }
        }
        if(state.profile?.role==='admin'){
          try{
            state.maintenanceAudit=await apiList('maintenance_audit_log');
          }catch(error){
            state.maintenanceAuditError=error;
          }
        }
        state.deletionDataVerified=state.profile?.role==='admin'
          &&!state.paymentError&&!state.refundError&&!state.auditError
          &&[state.orders,state.revenue,state.rentalPayments,state.rentalRefunds,state.accounts,state.journalEntries,state.journalLines,state.rentalOrderAudit].every(Array.isArray);
      }catch(error){
        state.financialError=error;
      }
    }
    if(!state.reportStart){
      const base=new Date();
      state.reportStart=localDate(new Date(base.getFullYear(),base.getMonth(),1));
      state.reportEnd=localDate(new Date(base.getFullYear(),base.getMonth()+1,0));
    }
    render();
  }catch(error){
    const page=$('#page-'+state.page),panel=document.createElement('div'),title=document.createElement('h3'),detail=document.createElement('p'),hint=document.createElement('p'),retry=document.createElement('button'),demo=document.createElement('button');
    const missingFunction=error.code==='PGRST202'||/list_(inventory|rental_orders|rental_order_items)_financial/.test(error.message||'');
    panel.className='panel p-5';
    title.className='font-bold';
    title.textContent='Data gagal dimuat';
    detail.className='text-sm text-slate-500 mt-2';
    detail.textContent=error.message||'Periksa koneksi Supabase dan hak akses tabel.';
    hint.className='text-sm text-amber-400 mt-3';
    hint.textContent=missingFunction?'RPC finansial belum tersedia. Pastikan migration 20261027080000_harden_core_operations.sql sudah berhasil dijalankan, lalu buka Supabase Settings → API → Reload schema cache dan tekan Coba Lagi. Demo Offline tersedia terpisah dari data cloud.':error.message?.includes('accounting_accounts')?'Fondasi laporan akuntansi belum ada di database. Terapkan migration 20261027090000_accounting_reports.sql setelah migration hardening dan uji backup.':'Periksa koneksi Supabase dan hak akses, atau buka Demo Offline untuk melihat data contoh lokal.';
    retry.className='btn-secondary mt-4 mr-2';
    retry.textContent='Coba lagi';
    retry.onclick=load;
    demo.className='btn-primary mt-4';
    demo.textContent='Buka Demo Offline';
    demo.onclick=()=>{location.search='?demo=1'};
    panel.replaceChildren(title,detail,hint,retry,demo);
    page.replaceChildren(panel);
  }
}
function render(){renderDashboard();renderInventory();renderRentals();renderMaintenance();renderCompletedMaintenanceCancelButtons();renderRevenue();renderReports();enhanceOperationalTables();updateHeader()}
function enhanceOperationalTables(){
  const tables=[
    ...$('#page-inventory').querySelectorAll('.data-table'),
    $('#page-rentals').querySelector('.table-wrap .data-table'),
    $('#page-maintenance').querySelector('.table-wrap .data-table'),
    ...$('#page-revenue').querySelectorAll('.table-wrap .data-table'),
    $('#page-reports').querySelector('.report-card .data-table')
  ].filter(Boolean);
  tables.forEach(table=>{
    const wrap=table.closest('.table-wrap'),body=table.tBodies[0];
    if(!wrap||!body||table.dataset.controlsReady)return;
    table.dataset.controlsReady='true';
    const tools=document.createElement('div');
    tools.className='table-tools';
    const search=document.createElement('input');
    search.type='search';search.className='input table-search';search.placeholder='Cari di tabel...';search.setAttribute('aria-label','Cari dalam tabel');
    const pageSize=document.createElement('select');
    pageSize.className='input table-page-size';pageSize.setAttribute('aria-label','Jumlah baris per halaman');
    pageSize.innerHTML='<option value="10">10 baris</option><option value="25">25 baris</option><option value="50">50 baris</option>';
    const count=document.createElement('span');count.className='table-count';
    const previous=document.createElement('button');previous.type='button';previous.className='btn-secondary table-page-button';previous.textContent='Sebelumnya';
    const next=document.createElement('button');next.type='button';next.className='btn-secondary table-page-button';next.textContent='Berikutnya';
    const pager=document.createElement('div');pager.className='table-pager';pager.append(count,previous,next);
    tools.append(search,pageSize,pager);wrap.before(tools);
    let page=0,sortColumn=-1,sortDirection=1;
    const renderRows=()=>{
      const allRows=[...body.rows];
      if(sortColumn>=0)allRows.sort((left,right)=>{
        const a=(left.cells[sortColumn]?.innerText||'').trim(),b=(right.cells[sortColumn]?.innerText||'').trim();
        const cleanA=a.replace(/[^\d,.-]/g,'').replace(/\./g,'').replace(',','.'),cleanB=b.replace(/[^\d,.-]/g,'').replace(/\./g,'').replace(',','.');
        const numericA=/\d/.test(cleanA)&&Number.isFinite(Number(cleanA)),numericB=/\d/.test(cleanB)&&Number.isFinite(Number(cleanB));
        const comparison=numericA&&numericB?Number(cleanA)-Number(cleanB):a.localeCompare(b,'id',{numeric:true,sensitivity:'base'});
        return comparison*sortDirection;
      });
      const needle=search.value.trim().toLocaleLowerCase();
      const filtered=allRows.filter(row=>!needle||row.innerText.toLocaleLowerCase().includes(needle));
      const size=Number(pageSize.value),pages=Math.max(1,Math.ceil(filtered.length/size));
      page=Math.min(page,pages-1);
      const visible=new Set(filtered.slice(page*size,(page+1)*size));
      allRows.forEach(row=>{row.hidden=!visible.has(row)});
      count.textContent=filtered.length?`${page*size+1}–${Math.min((page+1)*size,filtered.length)} dari ${filtered.length}`:'Tidak ada hasil';
      previous.disabled=page===0;next.disabled=page>=pages-1;
    };
    search.addEventListener('input',()=>{page=0;renderRows()});
    pageSize.addEventListener('change',()=>{page=0;renderRows()});
    previous.addEventListener('click',()=>{page--;renderRows()});
    next.addEventListener('click',()=>{page++;renderRows()});
    [...table.tHead.rows[0].cells].forEach((header,index)=>{
      if(header.colSpan>1||!header.innerText.trim())return;
      header.tabIndex=0;header.setAttribute('role','button');header.title='Urutkan berdasarkan kolom';
      const sort=()=>{sortDirection=sortColumn===index?-sortDirection:1;sortColumn=index;page=0;renderRows()};
      header.addEventListener('click',sort);
      header.addEventListener('keydown',event=>{if(event.key==='Enter'||event.key===' '){event.preventDefault();sort()}});
    });
    renderRows();
  });
}
function updateHeader(){const map={dashboard:['Dashboard','Operational overview & accounting monitor'],inventory:['Inventory','Asset readiness and stock control'],rentals:['Rental Orders','Booking, availability & return'],maintenance:['Maintenance','Service tickets and maintenance costs'],revenue:['Revenue Ledger','Unearned and earned rental revenue'],reports:['Laporan Keuangan','Laporan berbasis jurnal terposting']};if(['revenue','reports'].includes(state.page)&&!canViewRevenue())state.page='dashboard';$('#pageTitle').textContent=map[state.page][0];$('#pageSub').textContent=map[state.page][1];$$('.page').forEach(x=>x.classList.add('hidden'));$('#page-'+state.page).classList.remove('hidden');$$('.nav-item').forEach(x=>{x.classList.toggle('active',x.dataset.page===state.page);if(['revenue','reports'].includes(x.dataset.page))x.classList.toggle('hidden',!canViewRevenue())})}
function go(page){if(['revenue','reports'].includes(page)&&!canViewRevenue()){toast('Akses laporan keuangan hanya untuk Admin dan Finance');return}state.page=page;updateHeader()}
function openDashboardNotifications(){state.page='dashboard';updateHeader();$('#notificationPanel')?.scrollIntoView({behavior:'smooth',block:'center'})}
function legacyRentalRecognitionMismatches(adjusted=true){
  const orders=new Map(state.orders.map(order=>[order.id,order]));
  const entries=[...new Map(journalRows(adjusted).map(row=>[row.entry.id,row.entry])).values()];
  return entries.filter(entry=>{
    const order=entry.source_type==='rental_completion'?orders.get(entry.source_id):null;
    return order&&order.end_date&&entry.entry_date!==order.end_date;
  });
}
function renderDashboard(){
  destroyDashboardCharts();
  const {start,end}=dashboardRange();
  const periodValid=Boolean(start&&end&&start<=end);
  const matchesPeriod=value=>periodValid&&value>=start&&value<=end;
  const adjustedDateDataIncomplete=Boolean(state.dateAdjustmentError||state.transactionDateAdjustmentError||state.transactionDateAuditError);
  const dateAuditErrors=[
    ['rental_accounting_date_adjustments',state.dateAdjustmentError],
    ['rental_transaction_date_adjustment_queue',state.transactionDateAdjustmentError],
    ['rental_transaction_date_audit_log',state.transactionDateAuditError]
  ].filter(([,error])=>error);
  const queryErrorDetails=errors=>{
    if(!errors.length)return '';
    const schemaCacheUnavailable=errors.some(([,error])=>error.code==='PGRST205');
    return `<details class="mt-2"><summary>Lihat detail teknis sumber data</summary>${schemaCacheUnavailable?'<p class="mt-2">Supabase PostgREST tidak menemukan tabel pada schema cache. Pastikan migration terkait sudah diterapkan pada project ini; jika sudah, minta reload schema cache API. Dashboard memakai basis as-issued sampai pembacaan audit berhasil; basis as-adjusted belum tersedia.</p>':''}<ul class="mt-2">${errors.map(([source,error])=>`<li><code>${source}</code>${error.code?` (${escapeHtml(error.code)})`:''}: ${escapeHtml(error.message||'Permintaan data gagal')}</li>`).join('')}</ul></details>`;
  };
  // If date audit sources are unavailable, use original posted dates (as-issued) and label them clearly.
  const dashboardUsesIssuedDates=adjustedDateDataIncomplete;
  const rows=journalRows(!dashboardUsesIssuedDates),accountsByCode=new Map(state.accounts.map(account=>[account.account_code,account]));
  const accountMovement=(code,from,to,normal='credit')=>{
    const account=accountsByCode.get(code);
    if(!account)return 0;
    return rows.filter(row=>row.account.id===account.id&&matchesPeriod(row.entry.entry_date)&&row.entry.entry_date>=from&&row.entry.entry_date<=to)
      .reduce((sum,row)=>sum+(normal==='debit'?Number(row.line.debit)-Number(row.line.credit):Number(row.line.credit)-Number(row.line.debit)),0);
  };
  const total=state.items.reduce((sum,item)=>sum+Number(item.total_stock||0),0);
  const rented=state.items.reduce((sum,item)=>sum+Number(item.rented_stock||0),0);
  const maintenanceUnits=state.items.reduce((sum,item)=>sum+Number(item.maintenance_stock||0),0);
  const ready=Math.max(0,total-rented-maintenanceUnits);
  const utilization=total?Math.round(rented/total*100):0;
  const periodOrders=state.orders.filter(order=>order.order_status!=='cancelled'&&matchesPeriod(order.start_date));
  const productStats=new Map(state.items.map(item=>[item.id,{
    item,units:0,orderIds:new Set(),revenue:0,revenueAvailable:canViewRevenue()
  }]));
  const orderStartDates=new Map(periodOrders.map(order=>[order.id,order.start_date]));
  state.orderItems.forEach(line=>{
    if(!orderStartDates.has(line.order_id))return;
    const stats=productStats.get(line.item_id);
    if(!stats)return;
    stats.units+=Number(line.qty)||0;
    stats.orderIds.add(line.order_id);
    if(line.subtotal===undefined||line.subtotal===null||!Number.isFinite(Number(line.subtotal))){
      stats.revenueAvailable=false;
    }else{
      stats.revenue+=Number(line.subtotal);
    }
  });
  const productRows=[...productStats.values()].map(stats=>({
    item:stats.item,units:stats.units,transactions:stats.orderIds.size,
    revenue:stats.revenue,revenueAvailable:stats.revenueAvailable
  }));
  const productSortValue=row=>row[state.productAnalyticsSort];
  const productSortDirection=state.productAnalyticsDirection==='asc'?1:-1;
  const sortedProductRows=[...productRows].sort((a,b)=>{
    const primary=(productSortValue(a)-productSortValue(b))*productSortDirection;
    if(primary)return primary;
    for(const key of ['transactions','units','revenue']){
      if(key!==state.productAnalyticsSort&&a[key]!==b[key])return b[key]-a[key];
    }
    return a.item.name.localeCompare(b.item.name,'id');
  });
  const topProducts=productRows.filter(row=>row.transactions>0).sort((a,b)=>
    b.transactions-a.transactions||b.units-a.units||a.item.name.localeCompare(b.item.name,'id')
  ).slice(0,5);
  const productRevenueCell=row=>canViewRevenue()
    ?row.revenueAvailable?money(row.revenue):'Tidak tersedia'
    :'Khusus Admin/Finance';
  const productTopMarkup=topProducts.length
    ?`<div class="table-wrap"><table class="data-table"><thead><tr><th>Rank</th><th>Barang</th><th>Jumlah Disewa</th><th>Order</th>${canViewRevenue()?'<th>Pendapatan</th>':''}</tr></thead><tbody>${topProducts.map((row,index)=>`<tr><td>#${index+1}</td><td><b>${escapeHtml(row.item.name)}</b><small class="block text-slate-500">${escapeHtml(row.item.category||'')}</small></td><td>${row.units}</td><td>${row.transactions}</td>${canViewRevenue()?`<td>${productRevenueCell(row)}</td>`:''}</tr>`).join('')}</tbody></table></div>`
    :'<div class="empty">Belum ada barang disewa pada periode ini.</div>';
  const productSortLabel=(key,label)=>`<button type="button" class="table-sort-button" aria-label="Urutkan berdasarkan ${label}" onclick="sortProductRentalAnalytics('${key}')">${label}${state.productAnalyticsSort===key?(state.productAnalyticsDirection==='desc'?' ↓':' ↑'):''}</button>`;
  const productRowsMarkup=sortedProductRows.length
    ?`<div class="table-wrap"><table class="data-table"><thead><tr><th>Rank</th><th>Nama Barang</th><th>Kategori</th><th>${productSortLabel('units','Total Disewa')}</th><th>${productSortLabel('transactions','Jumlah Transaksi')}</th>${canViewRevenue()?`<th>${productSortLabel('revenue','Pendapatan')}</th>`:''}</tr></thead><tbody>${sortedProductRows.map((row,index)=>`<tr><td>${index+1}</td><td><b>${escapeHtml(row.item.name)}</b><small class="block text-slate-500">${escapeHtml(row.item.item_code||'')}</small></td><td>${escapeHtml(row.item.category||'-')}</td><td>${row.units}</td><td>${row.transactions}</td>${canViewRevenue()?`<td>${productRevenueCell(row)}</td>`:''}</tr>`).join('')}</tbody></table></div>`
    :'<div class="empty">Data master barang belum tersedia.</div>';
  const productAnalyticsMarkup=`<section class="panel product-analytics mb-5"><div class="product-analytics-heading"><div><span class="kicker">PRODUCT RENTAL ANALYTICS</span><h3 class="text-xl font-bold mt-1">Barang paling sering disewa</h3><p class="text-xs text-slate-500 mt-1">Periode ${fmtDate(start)} — ${fmtDate(end)} · tanggal mulai rental (start_date), order dibatalkan tidak dihitung.</p></div><span class="badge badge-indigo">${productRows.length} barang</span></div><div class="report-note mb-4">Satu transaksi dihitung per barang per order (unik), sedangkan total unit dan subtotal mengakumulasi seluruh baris detail barang. Nilai pendapatan adalah subtotal kontrak pada rental_order_items, bukan pengakuan pendapatan jurnal. Detail yang tidak tersedia tidak direkonstruksi.</div><div class="grid grid-cols-1 xl:grid-cols-2 gap-5"><div><h4 class="font-bold mb-2">Top 5 Most Rented Products</h4>${productTopMarkup}</div><div><h4 class="font-bold mb-2">Ranking jumlah order per barang</h4><div class="chart-container product-rental-chart-container" style="height:${Math.max(260,productRows.length*34)}px"><canvas id="productRentalsChart" aria-label="Grafik jumlah order per barang"></canvas></div></div></div><div class="mt-5"><h4 class="font-bold mb-2">Ranking Seluruh Barang</h4>${productRowsMarkup}</div></section>`;
  const cashTransactions=rentalCashTransactions(!dashboardUsesIssuedDates);
  const activeOrders=state.orders.filter(order=>order.order_status==='active_rent').length;
  const completedOrders=state.orders.filter(order=>order.order_status==='completed'&&matchesPeriod(order.end_date)).length;
  const uniqueCustomers=new Set(periodOrders.map(order=>String(order.customer_name||'').trim().toLocaleLowerCase()).filter(Boolean)).size;
  const earned=canViewRevenue()&&!state.financialError?accountMovement('4101',start,end):0;
  const periodRevenue=earned;
  const cashReceived=canViewRevenue()&&!state.financialError&&!state.paymentError
    ?cashTransactions.filter(row=>row.type!=='Refund'&&!row.isTest&&matchesPeriod(row.date)).reduce((sum,row)=>sum+row.amount,0)
    :null;
  const receivableAccount=accountsByCode.get('1201');
  const receivableBalance=canViewRevenue()&&!state.financialError&&receivableAccount?rows.filter(row=>row.account.id===receivableAccount.id&&row.entry.entry_date<=end).reduce((sum,row)=>sum+Number(row.line.debit)-Number(row.line.credit),0):null;
  const maintenanceExpense=canViewRevenue()&&!state.financialError?accountMovement('5101',start,end,'debit'):0;
  const upcomingOrders=state.orders.filter(order=>['booked','active_rent'].includes(order.order_status)&&order.end_date>=today()).sort((a,b)=>a.start_date.localeCompare(b.start_date)).slice(0,6);
  const recentOrders=[...periodOrders].sort((a,b)=>b.start_date.localeCompare(a.start_date)||b.end_date.localeCompare(a.end_date)).slice(0,5);
  const outstandingOrders=canViewRevenue()&&!state.financialError?state.orders.filter(order=>order.order_status!=='cancelled'&&matchesPeriod(order.start_date)&&rentalContractOutstanding(order)>0).slice(0,5):[];
  const openMaintenance=state.maint.filter(ticket=>!['completed','cancelled'].includes(ticket.status)).slice(0,5);
  const alertEnd=localDate(new Date(new Date().getFullYear(),new Date().getMonth(),new Date().getDate()+7));
  const notifications=[
    ...state.orders.filter(order=>order.order_status==='booked'&&order.start_date>=today()&&order.start_date<=alertEnd).map(order=>({title:'Rental segera dimulai',detail:`${order.event_name} · ${fmtDate(order.start_date)}`,page:'rentals'})),
    ...state.orders.filter(order=>order.order_status==='active_rent'&&order.end_date<today()).map(order=>({title:'Pengembalian melewati jadwal',detail:`${order.event_name} · jadwal ${fmtDate(order.end_date)}`,page:'rentals'})),
    ...state.maint.filter(ticket=>ticket.status==='in_progress'||(ticket.status==='scheduled'&&ticket.scheduled_date<=alertEnd)).map(ticket=>({title:'Maintenance perlu ditindaklanjuti',detail:`${state.items.find(item=>item.id===ticket.item_id)?.name||'Peralatan'} · ${ticket.title}`,page:'maintenance'}))
  ];
  const presetOptions=[['7days','7 hari terakhir'],['30days','30 hari terakhir'],['month','Bulan ini'],['3months','3 bulan'],['6months','6 bulan'],['12months','12 bulan'],['year','Tahun ini'],['custom','Rentang khusus']];
  const filterMarkup=`<div class="dashboard-filter panel"><div><label for="dashboardPreset">Periode analitik</label><select id="dashboardPreset" class="input" onchange="dashboardRangeChanged(this.value)">${presetOptions.map(([value,label])=>`<option value="${value}" ${state.dashboardPreset===value?'selected':''}>${label}</option>`).join('')}</select></div>${state.dashboardPreset==='custom'?`<div class="dashboard-custom-range"><div><label for="dashboardStart">Dari tanggal</label><input id="dashboardStart" type="date" class="input" value="${start}"></div><div><label for="dashboardEnd">Sampai tanggal</label><input id="dashboardEnd" type="date" class="input" value="${end}"></div><button class="btn-primary" onclick="applyDashboardRange()">Terapkan</button></div>`:state.dashboardPreset==='year'?`<div class="dashboard-custom-range"><div><label for="dashboardYear">Tahun</label><input id="dashboardYear" type="number" min="2000" max="2100" class="input" value="${state.dashboardYear||new Date().getFullYear()}" onchange="state.dashboardYear=this.value;renderDashboard();renderRevenue()"></div></div>`:`<span class="text-xs text-slate-500">${periodValid?`${fmtDate(start)} — ${fmtDate(end)}`:'Pilih rentang tanggal yang valid'}</span>`}</div>`;
  const financeNotice=canViewRevenue()&&state.financialError?`<div class="report-note mb-5"><b>Analitik keuangan belum tersedia.</b> Dashboard operasional tetap aktif; section keuangan menampilkan status tidak tersedia sampai sumber Supabase dapat diverifikasi.<p class="mt-2">${escapeHtml(state.financialError.message||'RPC finansial Supabase tidak dapat dipanggil.')}</p><p class="mt-2">Pastikan seluruh migration akuntansi dan sinkronisasi telah diterapkan.</p><button class="btn-secondary mt-3" onclick="load()">Coba Lagi</button></div>`:'';
  const legacyRecognitionCount=legacyRentalRecognitionMismatches().length;
  const recognitionWarning=canViewRevenue()&&!state.financialError
    ?state.recognitionAdjustmentError
      ?`<div class="report-note mb-5">Status koreksi pengakuan periode tidak dapat diverifikasi. Periksa apakah migration periode transaksi sudah diterapkan dan akses tabel tersedia.${queryErrorDetails([['rental_recognition_adjustment_queue',state.recognitionAdjustmentError]])}</div>`
      :state.dateAdjustmentError
        ?`<div class="report-note mb-5">Audit tanggal transaksi dan tanggal posting tidak dapat diverifikasi; tinjau Revenue Ledger sebelum menilai arus kas.${queryErrorDetails(dateAuditErrors)}</div>`
      :`${state.recognitionAdjustments.some(row=>row.status==='pending')?`<div class="report-note mb-5">${state.recognitionAdjustments.filter(row=>row.status==='pending').length} pengakuan pendapatan menunggu permintaan koreksi Admin dan alur approval Finance. Laporan periode tertutup tidak diubah.</div>`:''}${state.transactionDateAdjustments.some(row=>['pending_approval','approved'].includes(row.status))?`<div class="report-note mb-5">${state.transactionDateAdjustments.filter(row=>['pending_approval','approved'].includes(row.status)).length} koreksi tanggal menunggu persetujuan Finance atau posting Finance berbeda pengguna; basis as-adjusted belum mencakupnya.</div>`:''}${state.transactionDateAdjustmentError?`<div class="report-note mb-5">Antrean koreksi tanggal tidak dapat diverifikasi; laporan as-adjusted belum dapat dipastikan lengkap.${queryErrorDetails([['rental_transaction_date_adjustment_queue',state.transactionDateAdjustmentError]])}</div>`:''}${state.periodReportSnapshotError?'<div class="report-note mb-5">Snapshot as-issued tidak dapat diverifikasi dari backend.</div>':''}${legacyRecognitionCount?`<div class="report-note mb-5">${legacyRecognitionCount} jurnal completion lama berbeda dari tanggal akhir rental. Histori tidak diubah otomatis; tinjau melalui kebijakan koreksi periode.</div>`:''}`
    :'';
  const paymentNotice='';
  const financialDataUnavailable=Boolean(state.financialError);
  const financialValue=value=>financialDataUnavailable?'—':money(value);
  const financialUnavailableMessage='Data jurnal Supabase belum dapat diverifikasi.';
  const financeBasisLabel=dashboardUsesIssuedDates?'basis as-issued (tanggal posting asli; audit tanggal belum lengkap)':'basis as-adjusted (tanggal efektif setelah koreksi terposting)';
  const financialMetrics=canViewRevenue()
    ?`<section class="dashboard-financial-kpis mb-5" aria-labelledby="dashboardFinancialTitle"><div class="dashboard-section-heading"><div><span class="kicker">ACCOUNTING SNAPSHOT</span><h3 id="dashboardFinancialTitle">Ringkasan Keuangan</h3><p>${financeBasisLabel} · periode ${fmtDate(start)} — ${fmtDate(end)}</p></div></div>${financialDataUnavailable?`<div class="report-note mb-4" role="status">${escapeHtml(financialUnavailableMessage)} ${state.financialError?'<button class="btn-secondary ml-2" onclick="load()">Coba lagi</button>':''}</div>`:''}<div class="grid-auto"><div class="metric"><span class="kicker">Total Pendapatan Diakui</span><div class="value">${financialValue(earned)}</div><span class="text-xs text-slate-500">saldo kredit bersih akun 4101 · tanggal jurnal efektif</span></div><div class="metric"><span class="kicker">Pendapatan Per Bulan dalam Rentang</span><div class="value">${financialValue(periodRevenue)}</div><span class="text-xs text-slate-500">total pendapatan akuntansi pada filter aktif</span></div><div class="metric"><span class="kicker">Penerimaan Kas/Bank</span><div class="value">${cashReceived===null?'—':money(cashReceived)}</div><span class="text-xs text-slate-500">${state.paymentError?'Data penerimaan belum dapat diverifikasi.':'tanggal DP/pelunasan aktual · tanpa refund'}</span></div><div class="metric"><span class="kicker">Saldo Piutang Usaha</span><div class="value">${receivableBalance===null?'—':money(receivableBalance)}</div><span class="text-xs text-slate-500">saldo akun 1201 sampai ${fmtDate(end)}</span></div><div class="metric"><span class="kicker">Beban Maintenance</span><div class="value">${financialValue(maintenanceExpense)}</div><span class="text-xs text-slate-500">saldo debit bersih akun 5101 pada periode</span></div></div></section>`
    :'';
  const financeChartPanel=(id,title,description,label,ready,message)=>`<div class="panel chart-panel"><div class="chart-heading"><div><h3 class="font-bold">${title}</h3><p class="text-xs text-slate-500">${description}</p></div></div><div class="chart-container">${ready?`<canvas id="${id}" aria-label="${label}"></canvas>`:`<div class="chart-empty" role="status">${escapeHtml(message)}</div>`}</div></div>`;
  const operationalChartsMarkup=`<div class="panel chart-panel"><div class="chart-heading"><div><h3 class="font-bold">Volume Pesanan Rental</h3><p class="text-xs text-slate-500">Jumlah order mulai per hari/bulan dalam filter aktif</p></div></div><div class="chart-container"><canvas id="ordersChart" aria-label="Grafik jumlah transaksi rental"></canvas></div></div><div class="panel chart-panel"><div class="chart-heading"><div><h3 class="font-bold">Aktif dan Selesai</h3><p class="text-xs text-slate-500">Booking menurut tanggal mulai, rental selesai menurut tanggal akhir, aktif saat ini menurut rentang operasional</p></div></div><div class="chart-container"><canvas id="statusChart" aria-label="Grafik rental aktif dan selesai"></canvas></div></div><div class="panel chart-panel"><div class="chart-heading"><div><h3 class="font-bold">Pelanggan Aktif</h3><p class="text-xs text-slate-500">Pelanggan unik berdasarkan tanggal mulai rental</p></div></div><div class="chart-container"><canvas id="customerChart" aria-label="Grafik pelanggan aktif"></canvas></div></div><div class="panel chart-panel"><div class="chart-heading"><div><h3 class="font-bold">Utilisasi Inventory Saat Ini</h3><p class="text-xs text-slate-500">Unit disewa, maintenance, dan siap dari master inventory</p></div></div><div class="chart-container"><canvas id="inventoryUtilizationChart" aria-label="Grafik utilisasi inventory"></canvas></div></div>`;
  const financeChartsReady=canViewRevenue()&&!state.financialError;
  const financeChartUnavailableMessage='Data jurnal Supabase belum dapat diverifikasi.';
  const financeChartsMarkup=canViewRevenue()
    ?`<section class="dashboard-financial-charts" aria-labelledby="dashboardFinancialChartsTitle"><div class="dashboard-section-heading"><div><span class="kicker">POSTED ACCOUNTING DATA</span><h3 id="dashboardFinancialChartsTitle">Grafik Keuangan</h3><p>${financeBasisLabel}; grafik menggunakan tanggal jurnal/penerimaan sesuai basis yang ditampilkan pada KPI.</p></div></div><div class="grid grid-cols-1 xl:grid-cols-2 gap-5">${financeChartPanel('revenueChart','Tren Pendapatan','Pendapatan bersih akun 4101 menurut periode jurnal efektif.','Grafik tren pendapatan akuntansi',financeChartsReady,financeChartUnavailableMessage)}${financeChartPanel('cashChart','Penerimaan Kas/Bank','DP dan pelunasan menurut tanggal penerimaan aktual; refund mengurangi arus kas bersih.','Grafik penerimaan kas rental',financeChartsReady&&!state.paymentError,state.paymentError?'Data penerimaan belum dapat diverifikasi.':financeChartUnavailableMessage)}${financeChartPanel('categoryChart','Pendapatan berdasarkan Kategori','Alokasi proporsional dari pendapatan completion pada jurnal terposting.','Grafik pendapatan akuntansi berdasarkan kategori',financeChartsReady,financeChartUnavailableMessage)}</div></section>`
    :'';
  const adjustedDataNotice=canViewRevenue()&&adjustedDateDataIncomplete
    ?`<div class="report-note mb-5" role="status"><b>Mode tanggal as-issued aktif.</b> Sumber audit/pemetaan tanggal belum lengkap, jadi KPI dan grafik keuangan ditampilkan memakai tanggal jurnal/penerimaan asli yang tersimpan. Angka ini bukan basis as-adjusted. Setelah tabel audit tersedia dan data berhasil dimuat ulang, dashboard kembali memakai tanggal efektif hasil koreksi.${queryErrorDetails(dateAuditErrors)}</div>`
    :'';
  const chartsMarkup=`<section class="dashboard-operational-charts mb-5" aria-labelledby="dashboardOperationalChartsTitle"><div class="dashboard-section-heading"><div><span class="kicker">OPERATIONS</span><h3 id="dashboardOperationalChartsTitle">Grafik Operasional</h3></div></div><div class="grid grid-cols-1 xl:grid-cols-2 gap-5">${operationalChartsMarkup}</div></section>${financeChartsMarkup}`;
  const eventMarkup=upcomingOrders.map(order=>`<div class="activity-row"><div><b>${order.event_name}</b><p class="text-xs text-slate-500">${order.customer_name} · ${fmtDate(order.start_date)} — ${fmtDate(order.end_date)}</p></div>${badge(order.order_status)}</div>`).join('')||'<div class="empty">Tidak ada rental mendatang.</div>';
  const recentMarkup=recentOrders.map(order=>`<div class="activity-row"><div><b>${order.order_number} · ${order.event_name}</b><p class="text-xs text-slate-500">${order.customer_name} · ${fmtDate(order.start_date)}</p></div>${badge(order.order_status)}</div>`).join('')||'<div class="empty">Belum ada transaksi rental.</div>';
  const balanceMarkup=canViewRevenue()&&!state.financialError?outstandingOrders.map(order=>`<div class="activity-row"><div><b>${escapeHtml(order.customer_name)}</b><p class="text-xs text-slate-500">${escapeHtml(order.order_number)} · sisa kontrak setelah DP dan pembayaran (bukan aging piutang)</p></div><strong>${money(rentalContractOutstanding(order))}</strong></div>`).join('')||'<div class="empty">Tidak ada nilai pesanan tersisa.</div>':'<div class="empty">Ringkasan nominal hanya tersedia untuk Admin dan Finance.</div>';
  const maintenanceMarkup=openMaintenance.map(ticket=>`<div class="activity-row"><div><b>${state.items.find(item=>item.id===ticket.item_id)?.name||'Peralatan'}</b><p class="text-xs text-slate-500">${ticket.title} · ${fmtDate(ticket.scheduled_date)}</p></div>${badge(ticket.status)}</div>`).join('')||'<div class="empty">Tidak ada tiket maintenance terbuka.</div>';
  const notificationMarkup=notifications.map(notification=>`<button class="notification-row" onclick="go('${notification.page}')"><span><b>${notification.title}</b><small>${notification.detail}</small></span><i class="fa-solid fa-chevron-right"></i></button>`).join('')||'<div class="empty">Tidak ada notifikasi operasional saat ini.</div>';
  $('#notificationCount').textContent=String(notifications.length);
  $('#notificationBtn').title=notifications.length?`${notifications.length} notifikasi operasional`:'Tidak ada notifikasi';
  $('#page-dashboard').innerHTML=`
    <div class="dashboard-intro mb-5">
      <div><span class="kicker">MAURENT · OPERATIONS & FINANCE</span><h3>Kelola operasional, pantau keuangan.</h3><p>${fmtDate(localDate(new Date()))} · Sumber angka finansial: jurnal terposting</p></div>
      <div class="dashboard-actions"><button class="btn-primary" onclick="go('rentals')"><i class="fa-solid fa-plus mr-2"></i>Rental Baru</button>${canViewRevenue()?'<button class="btn-secondary" onclick="go(&quot;reports&quot;)">Lihat Laporan</button>':''}</div>
    </div>
    ${filterMarkup}${financeNotice}${recognitionWarning}${adjustedDataNotice}${paymentNotice}
    <section class="dashboard-operational-kpis mb-5" aria-labelledby="dashboardOperationalKpisTitle">
      <div class="dashboard-section-heading"><div><span class="kicker">OPERATIONS</span><h3 id="dashboardOperationalKpisTitle">Ringkasan Operasional</h3></div></div>
      <div class="grid-auto">
        <div class="metric"><span class="kicker">Pesanan pada Periode</span><div class="value">${periodOrders.length}</div><span class="text-xs text-slate-500">tidak dibatalkan · tanggal mulai</span></div>
        <div class="metric"><span class="kicker">Rental Aktif</span><div class="value">${activeOrders}</div><span class="text-xs text-slate-500">sedang disewa saat ini</span></div>
        <div class="metric"><span class="kicker">Rental Selesai</span><div class="value">${completedOrders}</div><span class="text-xs text-slate-500">tanggal selesai dalam periode</span></div>
        <div class="metric"><span class="kicker">Pelanggan Unik</span><div class="value">${uniqueCustomers}</div><span class="text-xs text-slate-500">berdasarkan pesanan periode</span></div>
        <div class="metric"><span class="kicker">Total Inventory</span><div class="value">${total}</div><span class="text-xs text-slate-500">${state.items.length} jenis aset master</span></div>
        <div class="metric"><span class="kicker">Unit Tersedia</span><div class="value">${ready}</div><span class="text-xs text-slate-500">stok dapat disewakan</span></div>
        <div class="metric"><span class="kicker">Unit Sedang Disewa</span><div class="value">${rented}</div><span class="text-xs text-slate-500">stok rental aktif</span></div>
        <div class="metric"><span class="kicker">Unit Maintenance</span><div class="value">${maintenanceUnits}</div><span class="text-xs text-slate-500">stok tidak tersedia</span></div>
        <div class="metric"><span class="kicker">Utilisasi Stok Saat Ini</span><div class="value">${utilization}%</div><div class="progress mt-2"><i style="width:${utilization}%"></i></div></div>
      </div>
    </section>
    ${financialMetrics}${chartsMarkup}${productAnalyticsMarkup}
    <div id="notificationPanel" class="panel notification-panel mb-5"><div class="flex justify-between mb-3"><div><h3 class="font-bold">Pusat Notifikasi</h3><p class="text-xs text-slate-500">Rental mendekati tanggal mulai, pengembalian terlambat, dan maintenance aktif/jatuh jadwal.</p></div><span class="badge badge-indigo">${notifications.length}</span></div>${notificationMarkup}</div>
    <div class="grid grid-cols-1 xl:grid-cols-2 gap-5 mb-5">
      <div class="panel p-5"><div class="flex justify-between mb-4"><h3 class="font-bold">Jadwal Rental Mendatang</h3><button class="btn-secondary" onclick="go('rentals')">Rental</button></div>${eventMarkup}</div>
      <div class="panel p-5"><div class="flex justify-between mb-4"><h3 class="font-bold">Transaksi Rental Terbaru</h3><button class="btn-secondary" onclick="go('rentals')">Semua</button></div>${recentMarkup}</div>
      <div class="panel p-5"><div class="flex justify-between mb-4"><h3 class="font-bold">Nilai Pesanan Belum Lunas</h3>${canViewRevenue()?'<button class="btn-secondary" onclick="go(&quot;revenue&quot;)">Ledger</button>':''}</div><p class="text-xs text-slate-500 mb-3">Sisa nilai kontrak setelah DP dan pembayaran, bukan saldo piutang aging.</p>${balanceMarkup}</div>
      <div class="panel p-5"><div class="flex justify-between mb-4"><h3 class="font-bold">Maintenance Perlu Tindak Lanjut</h3><button class="btn-secondary" onclick="go('maintenance')">Maintenance</button></div>${maintenanceMarkup}</div>
      <div class="panel p-5 xl:col-span-2"><div class="flex justify-between mb-4"><h3 class="font-bold">Pantauan Ketersediaan Peralatan</h3><button class="btn-secondary" onclick="go('inventory')">Inventory</button></div>${state.items.map(item=>{const available=Math.max(0,item.total_stock-item.rented_stock-item.maintenance_stock);return `<div class="mb-4"><div class="flex justify-between text-xs mb-1"><span>${escapeHtml(item.name)}</span><span>${available} tersedia · ${item.rented_stock} disewa · ${item.maintenance_stock} maintenance</span></div><div class="progress"><i style="width:${item.total_stock?Math.min(100,(item.rented_stock+item.maintenance_stock)/item.total_stock*100):0}%"></i></div></div>`}).join('')||'<div class="empty">Belum ada persediaan.</div>'}</div>
    </div>`;
  if(!periodValid)return;
  if(!window.Chart){
    $('#page-dashboard').insertAdjacentHTML('beforeend','<div class="report-note mb-5">Grafik tidak tersedia karena Chart.js gagal dimuat. Angka dan tabel tetap ditampilkan.</div>');
    return;
  }
  const buckets=dashboardBuckets(start,end);
  const labels=buckets.map(bucket=>bucket.label),keys=buckets.map(bucket=>bucket.key);
  const periodLineRows=rows.filter(row=>row.entry.entry_date>=start&&row.entry.entry_date<=end);
  const monthlyAccount=(code,field)=>keys.map(key=>periodLineRows.filter(row=>row.account.account_code===code&&row.entry.entry_date.startsWith(key)).reduce((sum,row)=>sum+Number(row.line[field]||0),0));
  const customerCounts=keys.map(key=>new Set(periodOrders.filter(order=>order.start_date.startsWith(key)).map(order=>String(order.customer_name||'').trim().toLocaleLowerCase()).filter(Boolean)).size);
  const orderCounts=keys.map(key=>periodOrders.filter(order=>order.start_date.startsWith(key)).length);
  const bucketBounds=key=>{
    if(key.length===10)return {start:key,end:key};
    const [year,month]=key.split('-').map(Number);
    return {start:`${key}-01`,end:localDate(new Date(year,month,0))};
  };
  const statusCounts={
    booked:keys.map(key=>{const bounds=bucketBounds(key);return state.orders.filter(order=>order.order_status==='booked'&&order.start_date>=bounds.start&&order.start_date<=bounds.end&&order.start_date>=start&&order.start_date<=end).length}),
    active_rent:keys.map(key=>{const bounds=bucketBounds(key);return state.orders.filter(order=>order.order_status==='active_rent'&&order.start_date<=bounds.end&&order.end_date>=bounds.start&&order.start_date<=end&&order.end_date>=start).length}),
    completed:keys.map(key=>{const bounds=bucketBounds(key);return state.orders.filter(order=>order.order_status==='completed'&&order.end_date>=bounds.start&&order.end_date<=bounds.end&&order.end_date>=start&&order.end_date<=end).length})
  };
  const chart=(id,config)=>{
    const canvas=$('#'+id);
    if(!canvas)return;
    const hasData=config.data.datasets.some(dataset=>
      Array.isArray(dataset.data)&&dataset.data.some(value=>Number(value)!==0)
    );
    const container=canvas.closest('.chart-container');
    const emptyState=container?.querySelector('.chart-empty');
    if(emptyState)emptyState.remove();
    canvas.hidden=!hasData;
    if(!hasData){
      const message=document.createElement('div');
      message.className='chart-empty';
      message.setAttribute('role','status');
      message.textContent='Tidak ada data untuk periode ini.';
      container?.append(message);
      return;
    }
    const existingChart=Chart.getChart?.(canvas);
    existingChart?.destroy();
    state.dashboardCharts.push(new Chart(canvas,config));
  };
  const chartColors={text:'#aab8ca',muted:'#71819a',grid:'#28364b',emerald:'#34d399',indigo:'#818cf8',amber:'#fbbf24',cyan:'#22d3ee'};
  const chartOptions={responsive:true,maintainAspectRatio:false,plugins:{legend:{labels:{color:chartColors.text}},tooltip:{callbacks:{label:context=>`${context.dataset.label||context.label}: ${money(context.parsed.y??context.parsed)}`}}},scales:{x:{ticks:{color:chartColors.muted},grid:{display:false}},y:{beginAtZero:true,ticks:{color:chartColors.muted,callback:value=>money(value)},grid:{color:chartColors.grid}}}};
  chart('ordersChart',{type:'bar',data:{labels,datasets:[{label:'Pesanan',data:orderCounts,backgroundColor:chartColors.indigo,borderRadius:6}]},options:{...chartOptions,scales:{...chartOptions.scales,y:{...chartOptions.scales.y,ticks:{stepSize:1,color:chartColors.muted}}}}});
  chart('statusChart',{type:'bar',data:{labels,datasets:[{label:'Booking terjadwal',data:statusCounts.booked,backgroundColor:chartColors.indigo,stack:'status'},{label:'Rental aktif saat ini',data:statusCounts.active_rent,backgroundColor:chartColors.emerald,stack:'status'},{label:'Rental selesai',data:statusCounts.completed,backgroundColor:chartColors.cyan,stack:'status'}]},options:{...chartOptions,scales:{...chartOptions.scales,x:{...chartOptions.scales.x,stacked:true},y:{...chartOptions.scales.y,stacked:true,ticks:{stepSize:1,color:chartColors.muted,callback:value=>value}}}}});
  chart('customerChart',{type:'bar',data:{labels,datasets:[{label:'Pelanggan aktif unik',data:customerCounts,backgroundColor:chartColors.emerald,borderRadius:6}]},options:{...chartOptions,scales:{...chartOptions.scales,y:{...chartOptions.scales.y,ticks:{stepSize:1,color:chartColors.muted}}}}});
  chart('inventoryUtilizationChart',{type:'bar',data:{labels:['Saat ini'],datasets:[{label:'Disewa',data:[rented],backgroundColor:chartColors.indigo,stack:'stock'},{label:'Maintenance',data:[maintenanceUnits],backgroundColor:chartColors.amber,stack:'stock'},{label:'Siap disewa',data:[ready],backgroundColor:chartColors.emerald,stack:'stock'}]},options:{...chartOptions,scales:{...chartOptions.scales,x:{...chartOptions.scales.x,stacked:true},y:{...chartOptions.scales.y,stacked:true,ticks:{stepSize:1,color:chartColors.muted,callback:value=>value}}}}});
  const productChartRows=[...productRows].sort((a,b)=>
    b.transactions-a.transactions||b.units-a.units||a.item.name.localeCompare(b.item.name,'id')
  );
  chart('productRentalsChart',{
    type:'bar',
    data:{
      labels:productChartRows.map(row=>row.item.name),
      datasets:[{
        label:'Jumlah order yang memuat barang',
        data:productChartRows.map(row=>row.transactions),
        backgroundColor:chartColors.indigo,
        borderRadius:5
      }]
    },
    options:{
      ...chartOptions,indexAxis:'y',
      plugins:{
        ...chartOptions.plugins,
        tooltip:{callbacks:{label:context=>`${context.parsed.x} order`}}
      },
      scales:{
        x:{beginAtZero:true,ticks:{stepSize:1,color:chartColors.muted,precision:0},grid:{color:chartColors.grid}},
        y:{ticks:{color:chartColors.muted,autoSkip:false},grid:{display:false}}
      }
    }
  });
  if(!canViewRevenue()||state.financialError)return;
  const itemMap=new Map(state.items.map(item=>[item.id,item]));
  const linesByEntry=new Map();
  state.journalLines.forEach(line=>{if(!linesByEntry.has(line.journal_entry_id))linesByEntry.set(line.journal_entry_id,[]);linesByEntry.get(line.journal_entry_id).push(line)});
  const orderLines=new Map();
  state.orderItems.forEach(line=>{if(!orderLines.has(line.order_id))orderLines.set(line.order_id,[]);orderLines.get(line.order_id).push(line)});
  const categoryTotals=new Map(),adjustedEntries=new Map();
  journalRows().filter(row=>['rental_completion','rental_completion_adjustment'].includes(row.entry.source_type)&&row.entry.entry_date>=start&&row.entry.entry_date<=end).forEach(row=>adjustedEntries.set(row.entry.id,row.entry));
  adjustedEntries.forEach(entry=>{
    const journalLines=linesByEntry.get(entry.id)||[];
    const revenue=journalLines.reduce((sum,line)=>{
      const account=state.accounts.find(account=>account.id===line.account_id);
      return sum+(account?.account_code==='4101'?Number(line.credit)-Number(line.debit):0);
    },0);
    const linesForOrder=orderLines.get(entry.source_id)||[];
    const valuedLines=linesForOrder.map(line=>({line,item:itemMap.get(line.item_id),amount:Number(line.subtotal??Number(line.qty)*Number(line.price_per_day||0))})).filter(row=>row.item&&row.amount>0);
    const totalValue=valuedLines.reduce((sum,row)=>sum+row.amount,0);
    if(!revenue||!totalValue)return;
    valuedLines.forEach(row=>{const category=row.item.category||'Lainnya';categoryTotals.set(category,(categoryTotals.get(category)||0)+revenue*row.amount/totalValue)});
  });
  chart('revenueChart',{type:'line',data:{labels,datasets:[{label:'Pendapatan sewa',data:monthlyAccount('4101','credit').map((value,index)=>value-monthlyAccount('4101','debit')[index]),borderColor:chartColors.emerald,backgroundColor:'#34d39922',fill:true,tension:.3}]},options:chartOptions});
  const cashAdvance=keys.map(key=>cashTransactions.filter(row=>row.type==='DP'&&!row.isTest&&row.date>=start&&row.date<=end&&row.date.startsWith(key)).reduce((sum,row)=>sum+row.amount,0));
  const cashSettlement=keys.map(key=>cashTransactions.filter(row=>row.type==='Pelunasan'&&!row.isTest&&row.date>=start&&row.date<=end&&row.date.startsWith(key)).reduce((sum,row)=>sum+row.amount,0));
  const cashRefund=keys.map(key=>cashTransactions.filter(row=>row.type==='Refund'&&!row.isTest&&row.date>=start&&row.date<=end&&row.date.startsWith(key)).reduce((sum,row)=>sum+row.amount,0));
  const estimatedCashByMonth=keys.map(key=>cashTransactions.filter(row=>row.isEstimated&&!row.isTest&&row.date>=start&&row.date<=end&&row.date.startsWith(key)).reduce((sum,row)=>sum+row.amount,0));
  const cashTotal=cashAdvance.map((amount,index)=>amount+cashSettlement[index]-cashRefund[index]);
  chart('cashChart',{type:'bar',data:{labels,datasets:[{type:'bar',label:'DP',data:cashAdvance,backgroundColor:chartColors.cyan,stack:'receipts'},{type:'bar',label:'Pelunasan',data:cashSettlement,backgroundColor:chartColors.indigo,stack:'receipts'},{type:'bar',label:'Refund',data:cashRefund.map(value=>-value),backgroundColor:chartColors.amber,stack:'receipts'},{type:'line',label:'Arus kas rental bersih',data:cashTotal,borderColor:chartColors.amber,backgroundColor:chartColors.amber,pointRadius:4,pointHoverRadius:6,tension:.2}]},options:{...chartOptions,interaction:{mode:'index',intersect:false},scales:{...chartOptions.scales,x:{...chartOptions.scales.x,stacked:true},y:{...chartOptions.scales.y,stacked:true}},plugins:{...chartOptions.plugins,legend:{display:true,labels:{color:chartColors.text}},tooltip:{...chartOptions.plugins.tooltip,callbacks:{label:context=>`${context.dataset.label}: ${money(context.parsed.y)}`,footer:items=>{const index=items[0]?.dataIndex,total=items.filter(item=>item.datasetIndex<3).reduce((sum,item)=>sum+Number(item.parsed.y||0),0),estimated=estimatedCashByMonth[index]||0;return [`Arus kas rental bersih: ${money(total)}`,...(estimated?[`Termasuk estimasi Owner: ${money(estimated)}`]:[]) ]}}}}}});
  chart('categoryChart',{type:'doughnut',data:{labels:[...categoryTotals.keys()],datasets:[{label:'Pendapatan',data:[...categoryTotals.values()],backgroundColor:['#818cf8','#34d399','#22d3ee','#fbbf24','#60a5fa','#a78bfa','#2dd4bf'],borderColor:'#111a29',borderWidth:3}]},options:{responsive:true,maintainAspectRatio:false,plugins:{legend:{position:'bottom',labels:{color:chartColors.text}},tooltip:{callbacks:{label:context=>`${context.label}: ${money(context.parsed)}`}}}}});
}
function renderInventory(){const rateHeader=canViewRevenue()?'<th>Rate/Hari</th>':'';$('#page-inventory').innerHTML=`<div class="flex justify-between items-center mb-5"><div><h3 class="text-xl font-bold">Equipment Inventory</h3><p class="text-xs text-slate-500">Sound, microphone, lighting, stage & genset</p></div>${canManageInventory()?'<button class="btn-primary" onclick="inventoryForm()"><i class="fa-solid fa-plus mr-2"></i>Tambah Alat</button>':''}</div><div class="table-wrap"><table class="data-table"><thead><tr><th>SKU</th><th>Peralatan</th><th>Kategori</th><th>Total</th><th>Rent</th><th>Maint</th><th>Ready</th>${rateHeader}<th>Status</th><th></th></tr></thead><tbody>${state.items.map(x=>`<tr><td class="font-mono text-indigo-300">${x.item_code}</td><td class="font-semibold">${x.name}</td><td>${x.category}</td><td>${x.total_stock}</td><td>${x.rented_stock}</td><td>${x.maintenance_stock}</td><td>${x.total_stock-x.rented_stock-x.maintenance_stock}</td>${canViewRevenue()?`<td>${money(x.rental_rate_per_day)}</td>`:''}<td>${badge(x.status)}</td><td>${canManageInventory()?`<button class="text-indigo-300" onclick="inventoryForm('${x.id}')"><i class="fa-solid fa-pen"></i></button>`:'-'}</td></tr>`).join('')}</tbody></table></div>`}
function inventoryForm(id){if(!canManageInventory()){toast('Akses inventory hanya Admin');return}const x=state.items.find(v=>v.id===id)||{item_code:'',name:'',category:'Sound System',total_stock:1,rented_stock:0,maintenance_stock:0,rental_rate_per_day:0,status:'ready'};openModal(id?'Edit Inventory':'Tambah Inventory',`<form id="inventoryForm" class="grid grid-cols-1 md:grid-cols-2 gap-4"><div><label>SKU</label><input id="fCode" class="input" required value="${x.item_code}"></div><div><label>Nama</label><input id="fName" class="input" required value="${x.name}"></div><div><label>Kategori</label><select id="fCat" class="input">${['Sound System','Microphone','Lighting','Stage & Rigging','Genset/Power'].map(v=>`<option ${x.category===v?'selected':''}>${v}</option>`).join('')}</select></div><div><label>Total Stok</label><input id="fTotal" type="number" min="${x.rented_stock+x.maintenance_stock}" class="input" required value="${x.total_stock}"></div><div><label>Biaya Sewa/Hari</label><input id="fRate" type="number" min="0" class="input" required value="${x.rental_rate_per_day}"></div><div><label>Status</label><select id="fStatus" class="input"><option value="ready">ready</option><option value="maintenance">maintenance</option><option value="out_of_service">out_of_service</option></select></div><div class="md:col-span-2 flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button class="btn-primary">Simpan</button></div></form>`);$('#fStatus').value=x.status;$('#inventoryForm').onsubmit=async e=>{e.preventDefault();const p={item_code:$('#fCode').value.trim(),name:$('#fName').value.trim(),category:$('#fCat').value,total_stock:+$('#fTotal').value,rental_rate_per_day:+$('#fRate').value,status:$('#fStatus').value};try{if(id)await apiUpdate('inventory_items',id,p);else await apiInsert('inventory_items',{...p,rented_stock:0,maintenance_stock:0});closeModal();await load();toast('Inventory tersimpan')}catch(error){toast(error.message||'Gagal menyimpan inventory')}}}
function canEditRentalBooking(order){
  if(!['admin','finance'].includes(state.profile?.role)||order?.order_status!=='booked'||Number(order.deposit_amount)!==0||state.financialError||state.paymentError||state.refundError)return false;
  const revenue=state.revenue.filter(record=>record.order_id===order.id),revenueIds=new Set(revenue.map(record=>record.id));
  return !revenue.length&&!state.rentalPayments.some(payment=>payment.order_id===order.id)&&!state.rentalRefunds.some(refund=>refund.order_id===order.id)&&!state.journalEntries.some(entry=>entry.source_id===order.id||revenueIds.has(entry.source_id));
}
function rentalDetails(orderId){
  const order=state.orders.find(row=>row.id===orderId);
  if(!order){toast('Pesanan tidak ditemukan');return}
  openModal(`Details · ${order.order_number}`,'<div class="empty" role="status" aria-live="polite"><i class="fa-solid fa-spinner fa-spin mr-2"></i>Memuat detail pesanan...</div>');
  window.requestAnimationFrame(()=>{
    try{renderRentalDetails(orderId)}
    catch(error){
      openModal(`Details · ${order.order_number}`,`<div class="report-note" role="alert"><b>Detail pesanan gagal ditampilkan.</b><p class="mt-2">${escapeHtml(error.message||'Kesalahan tidak diketahui')}</p><button type="button" class="btn-secondary mt-3" onclick="load()">Muat ulang data</button></div>`);
    }
  });
}
function renderRentalDetails(orderId){
  const order=state.orders.find(row=>row.id===orderId);if(!order)return;
  const lines=state.orderItems.filter(row=>row.order_id===order.id),revenue=state.revenue.filter(row=>row.order_id===order.id),payments=state.rentalPayments.filter(row=>row.order_id===order.id),refunds=state.rentalRefunds.filter(row=>row.order_id===order.id);
  const financialAccess=canViewRevenue()&&!state.financialError;
  const itemsKnown=lines.length>0;
  const lineTotalsAvailable=financialAccess&&itemsKnown&&lines.every(line=>
    line.price_per_day!==undefined&&line.price_per_day!==null
      &&line.subtotal!==undefined&&line.subtotal!==null
      &&Number.isFinite(Number(line.price_per_day))&&Number.isFinite(Number(line.subtotal))
  );
  const totalUnits=lines.reduce((sum,line)=>sum+(Number(line.qty)||0),0);
  const itemsSubtotal=lines.reduce((sum,line)=>sum+(Number(line.subtotal)||0),0);
  const itemRows=lines.map(line=>{
    const item=state.items.find(row=>row.id===line.item_id);
    return `<tr><td><b>${escapeHtml(item?.name||'Barang tidak ditemukan')}</b><small class="block text-slate-500">${escapeHtml(item?.item_code||'')}</small></td><td>${escapeHtml(item?.category||'Kategori tidak tersedia')}</td><td>${Number(line.qty)||0}</td>${financialAccess?`<td>${lineTotalsAvailable?money(line.price_per_day):'Tidak tersedia'}</td>`:''}<td>${Number(order.total_days)||0} hari</td>${financialAccess?`<td>${lineTotalsAvailable?money(line.subtotal):'Tidak tersedia'}</td>`:''}</tr>`;
  }).join('')||`<tr><td colspan="${financialAccess?6:4}" class="empty">Rincian barang tidak tersimpan untuk pesanan ini. Rincian tidak direkonstruksi dari total transaksi.</td></tr>`;
  const depositRecords=revenue.filter(isRentalDepositRecord);
  const settlementTotal=payments.reduce((sum,row)=>sum+Number(row.amount||0),0);
  const depositPaid=Number(order.deposit_amount)||0;
  const totalPaid=depositPaid+settlementTotal;
  const orderTotal=Number(order.total_amount)||0;
  const paymentStatus=state.paymentError
    ?'Data pembayaran belum lengkap'
    :totalPaid<=0?'Belum Bayar':totalPaid>=orderTotal?'Lunas':'DP';
  const remaining=state.paymentError?null:Math.max(orderTotal-totalPaid,0);
  const paymentHistory=[
    ...depositRecords.map(row=>({date:row.transaction_date,type:'DP',amount:Number(row.amount_recognized)||0,detail:row.notes||'Penerimaan DP'})),
    ...payments.map(row=>({date:row.paid_at,type:'Pelunasan',amount:Number(row.amount)||0,detail:`${paymentMethodLabel(row.payment_method)} · ${row.reference||'-'}`})),
    ...refunds.map(row=>({date:row.refunded_at,type:'Refund',amount:Number(row.amount)||0,detail:`${paymentMethodLabel(row.payment_method)} · ${row.reference||'-'}`}))
  ].sort((a,b)=>String(a.date||'').localeCompare(String(b.date||'')));
  const paymentHistoryMarkup=paymentHistory.map(row=>`<tr><td>${fmtDate(row.date)}</td><td>${escapeHtml(row.type)}</td><td>${escapeHtml(row.detail)}</td><td class="text-right">${money(row.amount)}</td></tr>`).join('')
    ||`<tr><td colspan="4" class="empty">Riwayat pembayaran belum tersedia.</td></tr>`;
  const paymentWarnings=`${state.paymentError?'<div class="report-note mb-3">Riwayat pelunasan tidak dapat diverifikasi. Sisa pembayaran dan status ditandai belum lengkap.</div>':''}${state.refundError?'<div class="report-note mb-3">Riwayat refund tidak dapat diverifikasi.</div>':''}${depositPaid>0&&!depositRecords.length?'<div class="report-note mb-3">Nilai DP tersedia pada pesanan, tetapi tanggal dan rincian penerimaan DP tidak tersedia pada revenue record.</div>':''}`;
  const financialDetail=canViewRevenue()
    ?state.financialError
      ?'<div class="report-note">Ringkasan nominal dan rincian finansial tidak dapat dimuat saat ini. Muat ulang data untuk memverifikasi akses Supabase.</div>'
      :`<section><h4 class="font-bold mb-3">Ringkasan Pembayaran</h4>${paymentWarnings}<div class="grid-auto mb-4"><div class="metric"><span class="kicker">Total Pesanan</span><div class="value">${money(orderTotal)}</div></div><div class="metric"><span class="kicker">DP Dibayarkan</span><div class="value">${money(depositPaid)}</div></div><div class="metric"><span class="kicker">Pelunasan Tercatat</span><div class="value">${state.paymentError?'—':money(settlementTotal)}</div></div><div class="metric"><span class="kicker">Sisa Pembayaran</span><div class="value">${remaining===null?'—':money(remaining)}</div></div><div class="metric"><span class="kicker">Status Pembayaran</span><div class="value text-base">${escapeHtml(paymentStatus)}</div></div><div class="metric"><span class="kicker">Refund Tercatat</span><div class="value">${state.refundError?'—':money(refunds.reduce((sum,row)=>sum+Number(row.amount||0),0))}</div></div></div><h4 class="font-bold mb-2">Riwayat Pembayaran</h4><div class="table-wrap"><table class="data-table"><thead><tr><th>Tanggal</th><th>Jenis</th><th>Rincian</th><th class="text-right">Jumlah</th></tr></thead><tbody>${paymentHistoryMarkup}</tbody></table></div></section>`
    :'';
  const createdAt=fmtTimestamp(order.created_at);
  const paymentAccessNotice=!canViewRevenue()
    ?'<div class="report-note">Ringkasan nominal dan pembayaran hanya dapat dilihat Admin dan Finance.</div>'
    :'';
  const detailTotal=financialAccess
    ?`<div class="details-total"><span>${lineTotalsAvailable?`Subtotal rincian barang (${totalUnits} unit)`:itemsKnown?'Subtotal rincian barang tidak tersedia':'Rincian barang tidak tersedia'}</span><b>${lineTotalsAvailable?money(itemsSubtotal):'—'}</b><span>Total nilai pesanan</span><b>${money(orderTotal)}</b></div>${lineTotalsAvailable&&itemsSubtotal!==orderTotal?'<p class="report-note mt-3">Subtotal detail barang berbeda dari total pesanan tersimpan. Nilai transaksi tidak disesuaikan otomatis.</p>':''}`
    :'';
  const paymentStatusBadge=paymentStatus==='Lunas'
    ?badge('fully_paid')
    :paymentStatus==='DP'
      ?badge('partially_paid')
      :paymentStatus==='Belum Bayar'
        ?badge('unpaid')
        :'<span class="badge badge-amber">Data belum lengkap</span>';
  openModal(`Details · ${order.order_number}`,`<div class="rental-details-content"><section class="rental-details-summary"><div class="rental-details-heading"><div><span class="kicker">RENTAL ORDER</span><h3>${escapeHtml(order.order_number)}</h3></div><div>${badge(order.order_status)} ${financialAccess?paymentStatusBadge:''}</div></div><div class="rental-details-grid"><div><span>Customer</span><b>${escapeHtml(order.customer_name)}</b></div><div><span>Event</span><b>${escapeHtml(order.event_name)}</b></div><div><span>Tanggal pemesanan / dicatat</span><b>${escapeHtml(createdAt)}</b></div><div><span>Mulai sewa</span><b>${fmtDate(order.start_date)}</b></div><div><span>Selesai sewa</span><b>${fmtDate(order.end_date)}</b></div><div><span>Durasi</span><b>${Number(order.total_days)||0} hari</b></div></div></section><section><div class="rental-details-section-heading"><h4>Rincian Barang yang Dipesan</h4><span>${itemsKnown?`${lines.length} baris barang`:'Rincian tidak tersedia'}</span></div><div class="table-wrap"><table class="data-table"><thead><tr><th>Nama Barang</th><th>Kategori</th><th>Qty</th>${financialAccess?'<th>Harga Sewa / Unit / Hari</th>':''}<th>Durasi Sewa</th>${financialAccess?'<th>Subtotal</th>':''}</tr></thead><tbody>${itemRows}</tbody></table></div>${detailTotal}</section>${financialDetail}${paymentAccessNotice}<div class="flex justify-end"><button type="button" class="btn-secondary" onclick="closeModal()">Tutup</button></div></div>`);
}
function renderRentals(){
  const financialColumns=canViewRevenue()?'<th>Total</th><th>DP</th>':'';
  $('#page-rentals').innerHTML=`<div class="flex justify-between items-center mb-5"><div><h3 class="text-xl font-bold">Rental Orders</h3><p class="text-xs text-slate-500">Kelola booking, ketersediaan, check-in dan riwayat. Edit hanya untuk booking tanpa transaksi finansial.</p></div><button class="btn-primary" onclick="rentalForm()"><i class="fa-solid fa-plus mr-2"></i>Rental Baru</button></div><div class="table-wrap"><table class="data-table"><thead><tr><th>Order</th><th>Customer / Event</th><th>Periode</th><th>Days</th>${financialColumns}<th>Status</th><th>Action</th></tr></thead><tbody>${state.orders.map(order=>`<tr><td class="font-mono text-indigo-300">${escapeHtml(order.order_number)}</td><td><b>${escapeHtml(order.customer_name)}</b><br><span class="text-slate-500">${escapeHtml(order.event_name)}</span></td><td>${fmtDate(order.start_date)} — ${fmtDate(order.end_date)}</td><td>${order.total_days}</td>${canViewRevenue()?`<td>${money(order.total_amount)}</td><td>${money(order.deposit_amount)}</td>`:''}<td>${badge(order.order_status)} ${canViewRevenue()?badge(order.payment_status):''}</td><td><div class="flex flex-wrap gap-2"><button type="button" class="btn-secondary text-xs" onclick="rentalDetails('${order.id}')">Details</button>${canEditRentalBooking(order)?`<button type="button" class="btn-secondary text-xs" onclick="rentalForm('${order.id}')">Edit</button>`:''}${order.order_status==='booked'?`<button class="btn-primary text-xs" onclick="changeRentalStatus('${order.id}','active_rent')">Mulai Rental</button>${canViewRevenue()?`<button class="btn-secondary text-xs" onclick="confirmCancelRental('${order.id}')">Batalkan</button>`:''}`:order.order_status==='active_rent'?`<button class="btn-secondary text-xs" onclick="returnForm('${order.id}')">Check-in</button>`:''}${state.profile?.role==='admin'?`<button class="btn-danger text-xs" onclick="confirmDeleteRental('${order.id}')">Hapus Salah Input</button>`:''}</div></td></tr>`).join('')||'<tr><td colspan="9" class="empty">Belum ada rental order.</td></tr>'}</tbody></table></div>${state.profile?.role==='admin'?renderRentalAuditLog():''}`;
}
function renderRentalAuditLog(){
  if(state.auditError||!state.rentalOrderAudit.length)return '';
  return `<div class="panel p-5 mt-5"><h3 class="font-bold mb-3">Riwayat Pembatalan, Klasifikasi & Penghapusan</h3><div class="table-wrap"><table class="data-table"><thead><tr><th>Waktu</th><th>Order</th><th>Aksi</th><th>Status Asal</th><th>Nilai</th><th>Pembayaran</th><th>Alasan</th><th>Aktor</th><th>Ringkasan</th></tr></thead><tbody>${state.rentalOrderAudit.map(entry=>{
    const action=entry.action==='hard_delete'?'Hard delete':entry.action==='edit_booking'?'Edit booking':entry.action==='payments_classified_test'?'Pembayaran diklasifikasi percobaan':entry.action==='legacy_deposit_classified_test'?'DP legacy diklasifikasi percobaan':entry.action==='legacy_penalty_classified_test'?'Denda legacy diklasifikasi percobaan':'Pembatalan';
    const summary=entry.action==='hard_delete'?`Jurnal ${Number(entry.financial_summary?.journal_entries_deleted||0)} · Baris ${Number(entry.financial_summary?.journal_lines_deleted||0)}`:entry.action==='payments_classified_test'?`${Number(entry.financial_summary?.payment_count||0)} pembayaran · ${money(entry.financial_summary?.payment_amount||0)} · jurnal ${Number(entry.financial_summary?.journal_entries_removed||0)} dihapus`:entry.action==='legacy_deposit_classified_test'?`${Number(entry.financial_summary?.legacy_deposit_revenue_records_classified||0)} Revenue · ${money(entry.financial_summary?.legacy_deposit_amount||0)} · tanpa jurnal`:entry.action==='legacy_penalty_classified_test'?`${Number(entry.financial_summary?.legacy_penalty_records_classified||0)} denda · ${money(entry.financial_summary?.legacy_penalty_amount||0)} · tanpa jurnal`:entry.action==='edit_booking'?'Detail perubahan tersimpan pada audit': 'Reservasi dilepas';
    return `<tr><td>${fmtDate(entry.occurred_at?.slice(0,10))}</td><td>${escapeHtml(entry.order_number)}</td><td>${action}</td><td>${escapeHtml(entry.previous_status)}</td><td>${money(entry.total_amount)}</td><td>${money(entry.recorded_payments)}</td><td>${escapeHtml(entry.reason)}</td><td>${escapeHtml(entry.actor_id||'-')}</td><td>${summary}</td></tr>`;
  }).join('')}</tbody></table></div></div>`;
}
function auditTimestampMatches(snapshotValue,recordValue){
  if(!snapshotValue||!recordValue)return false;
  const withUtc=value=>/[zZ]|[+-]\d{2}(?::?\d{2})?$/.test(value)?value:`${value}Z`;
  const snapshot=withUtc(String(snapshotValue)),record=withUtc(String(recordValue));
  if(Date.parse(snapshot)!==Date.parse(record))return false;
  const fraction=value=>(value.match(/T\d{2}:\d{2}:\d{2}\.(\d+)/)||[])[1]||'';
  return fraction(snapshot).padEnd(6,'0').slice(0,6)===fraction(record).padEnd(6,'0').slice(0,6);
}
function legacyPenaltyAuditValid(orderId,records){
  if(!records.length||state.auditError||records.some(record=>record.revenue_type!=='overdue_penalty'||Number(record.amount_recognized)<=0||(record.notes||'').trim().toLowerCase()!=='overdue fee'))return false;
  const ids=records.map(record=>record.id).sort(),amount=records.reduce((sum,record)=>sum+Number(record.amount_recognized),0);
  return state.rentalOrderAudit.some(entry=>{
    const summary=entry.financial_summary||{},auditIds=summary.legacy_penalty_revenue_ids;
    if(entry.order_id!==orderId||entry.action!=='legacy_penalty_classified_test'||!entry.actor_id||!Array.isArray(auditIds)||JSON.stringify([...auditIds].sort())!==JSON.stringify(ids)||Number(summary.legacy_penalty_amount)!==amount||Number(summary.legacy_penalty_records_classified)!==records.length)return false;
    const snapshots=summary.legacy_penalty_records;
    return Array.isArray(snapshots)&&snapshots.length===records.length&&records.every(record=>{
      const snapshot=snapshots.find(item=>item.id===record.id);
      return record.is_test&&record.test_classified_by===entry.actor_id&&record.test_classification_reason===entry.reason&&record.test_classified_at&&snapshot&&Number(snapshot.amount)===Number(record.amount_recognized)&&snapshot.is_test===true&&snapshot.classified_by===record.test_classified_by&&auditTimestampMatches(snapshot.classified_at,record.test_classified_at)&&snapshot.reason===record.test_classification_reason;
    });
  });
}
function journalAuditSnapshotMatches(summary,entries){
  if(!Array.isArray(summary.journal_entries)||summary.journal_entries.length!==entries.length||Number(summary.journal_entries_count)!==entries.length)return false;
  return entries.every(entry=>{
    const snapshot=summary.journal_entries.find(row=>row.id===entry.id);
    if(!snapshot||snapshot.source_type!==entry.source_type||snapshot.source_id!==entry.source_id)return false;
    const lines=state.journalLines.filter(line=>line.journal_entry_id===entry.id).map(line=>({id:line.id,account_code:state.accounts.find(account=>account.id===line.account_id)?.account_code,debit:Number(line.debit),credit:Number(line.credit)})).sort((a,b)=>a.id.localeCompare(b.id));
    if(!Array.isArray(snapshot.lines)||snapshot.lines.length!==lines.length)return false;
    return lines.every(line=>{
      const saved=snapshot.lines.find(row=>row.id===line.id);
      return saved&&saved.account_code===line.account_code&&Number(saved.debit)===line.debit&&Number(saved.credit)===line.credit;
    });
  });
}
function legacyDepositAuditValid(orderId,records){
  if(!records.length||state.auditError||records.some(record=>!record.is_test||!record.test_classified_by||!record.test_classified_at||!record.test_classification_reason||!['unearned_revenue','earned_revenue'].includes(record.revenue_type)||!['dp / booking deposit','dp booking'].includes((record.notes||'').trim().toLowerCase())||Number(record.amount_recognized)<=0))return false;
  const ids=records.map(record=>record.id).sort(),amount=records.reduce((sum,record)=>sum+Number(record.amount_recognized),0);
  return state.rentalOrderAudit.some(entry=>{
    const summary=entry.financial_summary||{};
    if(entry.order_id!==orderId||entry.action!=='legacy_deposit_classified_test'||!entry.actor_id||JSON.stringify([...(summary.legacy_deposit_revenue_ids||[])].sort())!==JSON.stringify(ids)||Number(summary.legacy_deposit_amount)!==amount||Number(summary.legacy_deposit_revenue_records_classified)!==records.length||Number(summary.advance_journals_found)!==0||summary.journal_created!==false)return false;
    const snapshots=summary.legacy_deposit_records;
    return Array.isArray(snapshots)&&snapshots.length===records.length&&records.every(record=>{
      const snapshot=snapshots.find(row=>row.id===record.id);
      return record.test_classified_by===entry.actor_id&&record.test_classification_reason===entry.reason&&snapshot&&Number(snapshot.amount)===Number(record.amount_recognized)&&snapshot.is_test===true&&snapshot.classified_by===record.test_classified_by&&auditTimestampMatches(snapshot.classified_at,record.test_classified_at)&&snapshot.reason===record.test_classification_reason;
    });
  });
}
function legacyAdvanceJournalAuditValid(orderId,records,entries){
  if(!records.length||state.auditError||records.length!==entries.length||records.some(record=>!record.is_test||!record.test_classified_by||!record.test_classified_at||!record.test_classification_reason))return false;
  const ids=records.map(record=>record.id).sort(),amount=records.reduce((sum,record)=>sum+Number(record.amount_recognized),0);
  return state.rentalOrderAudit.some(entry=>{
    const summary=entry.financial_summary||{};
    if(entry.order_id!==orderId||entry.action!=='legacy_advance_journals_classified_test'||!entry.actor_id||JSON.stringify([...(summary.legacy_advance_revenue_ids||[])].sort())!==JSON.stringify(ids)||Number(summary.legacy_advance_amount)!==amount||Number(summary.legacy_advance_revenue_records_classified)!==records.length||summary.journal_created!==false||!journalAuditSnapshotMatches(summary,entries))return false;
    const snapshots=summary.legacy_advance_records;
    return Array.isArray(snapshots)&&snapshots.length===records.length&&records.every(record=>{
      const snapshot=snapshots.find(row=>row.id===record.id);
      return record.test_classified_by===entry.actor_id&&record.test_classification_reason===entry.reason&&snapshot&&Number(snapshot.amount)===Number(record.amount_recognized)&&snapshot.is_test===true&&snapshot.classified_by===record.test_classified_by&&auditTimestampMatches(snapshot.classified_at,record.test_classified_at)&&snapshot.reason===record.test_classification_reason;
    });
  });
}
function rentalCompletionAuditValid(order,entries){
  if(!entries.length||state.auditError||order.order_status!=='completed')return false;
  const revenueRows=state.revenue.filter(record=>record.order_id===order.id&&record.revenue_type==='earned_revenue'&&record.notes==='Rental completion revenue');
  const revenueIds=revenueRows.map(record=>record.id).sort(),revenueTotal=revenueRows.reduce((sum,record)=>sum+Number(record.amount_recognized),0);
  return state.rentalOrderAudit.some(entry=>{
    const summary=entry.financial_summary||{};
    if(entry.order_id!==order.id||entry.action!=='rental_completion_classified_test'||!entry.actor_id||!entry.reason||JSON.stringify([...(summary.completion_journal_entry_ids||[])].sort())!==JSON.stringify(entries.map(row=>row.id).sort())||Number(summary.completion_total)!==Number(order.total_amount)||summary.journal_created!==false||!journalAuditSnapshotMatches(summary,entries)||JSON.stringify([...(summary.completion_revenue_record_ids||[])].sort())!==JSON.stringify(revenueIds)||Number(summary.completion_revenue_amount)!==revenueTotal||Number(summary.completion_revenue_count)!==revenueRows.length)return false;
    const snapshots=summary.completion_revenue_records;
    return Array.isArray(snapshots)&&snapshots.length===revenueRows.length&&revenueRows.every(record=>{
      const snapshot=snapshots.find(row=>row.id===record.id);
      return record.is_test&&record.test_classified_by===entry.actor_id&&record.test_classification_reason===entry.reason&&snapshot&&Number(snapshot.amount)===Number(record.amount_recognized)&&snapshot.is_test===true&&snapshot.classified_by===record.test_classified_by&&snapshot.reason===record.test_classification_reason&&auditTimestampMatches(snapshot.classified_at,record.test_classified_at);
    });
  });
}
function confirmCancelRental(orderId){
  if(!['admin','finance'].includes(state.profile?.role)){toast('Pembatalan booking hanya untuk Admin atau Finance');return}
  const order=state.orders.find(row=>row.id===orderId);
  if(!order||order.order_status!=='booked'){toast('Pembatalan tanpa koreksi hanya tersedia untuk booking yang belum diproses');return}
  if(state.financialError){toast('Data keuangan belum dapat diverifikasi. Muat ulang sebelum membatalkan booking.');return}
  const advances=state.revenue.filter(row=>row.order_id===order.id&&row.revenue_type==='unearned_revenue');
  if(Number(order.deposit_amount)>0&&state.refundError){toast('Data refund belum dapat diverifikasi. Terapkan migration refund dahulu.');return}
  const refundFields=advances.map(record=>{const refunded=state.rentalRefunds.filter(row=>row.revenue_record_id===record.id).reduce((sum,row)=>sum+Number(row.amount),0),remaining=Math.max(0,Number(record.amount_recognized)-refunded);return `<div class="grid md:grid-cols-4 gap-2 border-b border-slate-700 pb-3"><div class="md:col-span-4 text-sm">DP ${fmtDate(record.transaction_date)} · tersedia untuk refund ${money(remaining)}</div><input class="input rental-refund-amount" data-source-id="${escapeHtml(record.id)}" data-remaining="${remaining}" type="number" min="0" max="${remaining}" step="1" value="0" aria-label="Jumlah refund"><input class="input rental-refund-date" type="date" max="${today()}" aria-label="Tanggal refund aktual"><select class="input rental-refund-method" aria-label="Metode refund"><option value="cash">Tunai</option><option value="bank_transfer">Transfer Bank</option><option value="qris">QRIS</option><option value="other">Lainnya</option></select><input class="input rental-refund-reference" maxlength="120" placeholder="Referensi refund (opsional)" aria-label="Referensi refund"></div>`}).join('');
  const refundsBlock=advances.length?`<div><h4 class="font-semibold mb-2">Refund aktual DP (opsional)</h4><p class="text-xs text-slate-500 mb-3">Masukkan hanya dana yang benar-benar sudah dikembalikan. Sisa DP yang tidak direfund tetap sebagai liabilitas uang muka dan tidak otomatis menjadi pendapatan.</p><div class="space-y-3">${refundFields}</div></div>`:Number(order.deposit_amount)>0?'<div class="report-note">Rincian DP tidak dapat diverifikasi. Pembatalan diblokir sampai Revenue Ledger direkonsiliasi.</div>':'<p class="text-sm text-slate-500">Tidak ada DP yang tercatat untuk direfund.</p>';
  openModal('Konfirmasi Pembatalan Booking',`<form id="cancelRentalForm" class="space-y-4"><div class="report-note"><b>Nomor:</b> ${escapeHtml(order.order_number)}<br><b>Pelanggan:</b> ${escapeHtml(order.customer_name)}<br><b>Nilai rental:</b> ${money(order.total_amount)}<br><b>DP tercatat:</b> ${money(order.deposit_amount)}<br><b>Pembayaran pelunasan:</b> ${money(state.rentalPayments.filter(row=>row.order_id===order.id).reduce((sum,row)=>sum+Number(row.amount),0))}<br><b>Status:</b> ${escapeHtml(order.order_status)}<br><br>Booking belum dimulai. Refund hanya dijurnal jika benar-benar dibayarkan. DP yang tidak dikembalikan tetap menjadi liabilitas sampai ada keputusan terpisah. Jurnal penerimaan asli dan riwayat transaksi dipertahankan.</div>${refundsBlock}<div><label>Ketik nomor pesanan untuk konfirmasi</label><input id="cancelOrderNumber" class="input" required autocomplete="off"></div><div><label>Alasan pembatalan</label><textarea id="cancelReason" class="input" maxlength="500" required></textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Kembali</button><button type="submit" class="btn-danger">Konfirmasi Pembatalan</button></div></form>`);
  $('#cancelRentalForm').onsubmit=async event=>{
    event.preventDefault();const form=event.currentTarget,button=form.querySelector('button[type="submit"]');button.disabled=true;
    try{
      const refunds=$$('.rental-refund-amount').map(input=>{const amount=Number(input.value),remaining=Number(input.dataset.remaining);if(!Number.isFinite(amount)||amount<0||amount>remaining)throw new Error('Jumlah refund harus berada dalam saldo DP yang belum dikembalikan');if(amount===0)return null;const date=input.parentElement.querySelector('.rental-refund-date').value;if(!date)throw new Error('Tanggal refund wajib diisi');return {revenue_record_id:input.dataset.sourceId,amount,refunded_at:date,payment_method:input.parentElement.querySelector('.rental-refund-method').value,reference:input.parentElement.querySelector('.rental-refund-reference').value.trim(),idempotency_key:uid()}}).filter(Boolean);
      if(Number(order.deposit_amount)>0&&!advances.length)throw new Error('Rincian DP tidak dapat diverifikasi; rekonsiliasi dahulu');
      if(!advances.length&&Number(order.deposit_amount)===0)await cancelUnpaidRentalOrder(order.id,$('#cancelReason').value,$('#cancelOrderNumber').value);
      else await cancelBookedRentalOrder(order.id,$('#cancelReason').value,$('#cancelOrderNumber').value,refunds);
      closeModal();await load();toast('Booking dibatalkan; refund aktual dan saldo uang muka diperbarui')
    }
    catch(error){toast(error.message||'Pembatalan booking gagal')}
    finally{if(button.isConnected)button.disabled=false}
  };
}
function confirmDeleteRental(orderId){
  if(state.profile?.role!=='admin'){toast('Hard delete hanya tersedia untuk Admin');return}
  if(state.hardDeleteInProgress){toast('Penghapusan rental sedang diproses');return}
  if(!canHardDeleteRental()){
    openModal('Penghapusan belum dapat diproses','<div class="space-y-4"><p>Data pembayaran, refund, revenue, jurnal, atau audit belum lengkap atau belum dapat diverifikasi. Penghapusan dinonaktifkan untuk melindungi transaksi dan laporan.</p><p class="text-sm text-slate-500">Muat ulang data untuk memverifikasi kembali. Penghapusan hanya aktif setelah seluruh sumber finansial dan audit berhasil dimuat.</p><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Tutup</button><button id="retryRentalDeleteVerification" type="button" class="btn-primary">Coba verifikasi lagi</button></div></div>');
    $('#retryRentalDeleteVerification').onclick=async event=>{
      const button=event.currentTarget;button.disabled=true;button.textContent='Memeriksa...';
      try{
        await load();
        if(canHardDeleteRental()){closeModal();confirmDeleteRental(orderId)}
        else{button.disabled=false;button.textContent='Coba verifikasi lagi';toast('Verifikasi belum berhasil. Penghapusan tetap dilindungi.')}
      }catch(error){button.disabled=false;button.textContent='Coba verifikasi lagi';toast('Data belum dapat diverifikasi. Penghapusan tetap dilindungi.')}
    };
    return;
  }
  const order=state.orders.find(row=>row.id===orderId);if(!order)return;
  if(!['booked','cancelled','completed'].includes(order.order_status)){
    toast('Hard delete hanya tersedia untuk order berstatus booked, cancelled, atau completed');
    return;
  }
  const orderPayments=state.rentalPayments.filter(payment=>payment.order_id===order.id),payments=orderPayments.reduce((sum,payment)=>sum+Number(payment.amount),0);
  const receipts=Number(order.deposit_amount||0)+payments;
  const refunds=state.rentalRefunds.filter(refund=>refund.order_id===order.id),refundTotal=refunds.reduce((sum,refund)=>sum+Number(refund.amount),0);
  const receivable=rentalOutstanding(order);
  const completionEntries=state.journalEntries.filter(entry=>entry.source_type==='rental_completion'&&entry.source_id===order.id),completion=completionEntries[0];
  const revenue=state.revenue.filter(record=>record.order_id===order.id).reduce((sum,record)=>sum+Number(record.amount_recognized),0);
  const revenueIds=new Set(state.revenue.filter(record=>record.order_id===order.id).map(record=>record.id)),paymentIds=new Set(orderPayments.map(payment=>payment.id)),refundIds=new Set(refunds.map(refund=>refund.id));
  const journals=state.journalEntries.filter(entry=>(entry.source_type==='rental_completion'&&entry.source_id===order.id)||(['rental_advance_receipt','rental_penalty_assessed'].includes(entry.source_type)&&revenueIds.has(entry.source_id))||(entry.source_type==='rental_payment'&&paymentIds.has(entry.source_id))||(entry.source_type==='rental_advance_refund'&&refundIds.has(entry.source_id)));
  const journalLines=state.journalLines.filter(line=>journals.some(entry=>entry.id===line.journal_entry_id));
  const itemCount=state.orderItems.filter(item=>item.order_id===order.id).length;
  const orderRevenueRows=state.revenue.filter(record=>record.order_id===order.id);
  const allDepositRows=orderRevenueRows.filter(record=>['unearned_revenue','earned_revenue'].includes(record.revenue_type)&&['dp / booking deposit','dp booking'].includes((record.notes||'').trim().toLowerCase()));
  const legacyPenaltyRows=state.revenue.filter(record=>record.order_id===order.id&&record.revenue_type==='overdue_penalty');
  const unsupportedRevenueRows=orderRevenueRows.filter(record=>!((['unearned_revenue','earned_revenue'].includes(record.revenue_type)&&['dp / booking deposit','dp booking'].includes((record.notes||'').trim().toLowerCase()))||(record.revenue_type==='overdue_penalty'&&(record.notes||'').trim().toLowerCase()==='overdue fee')));
  const invalidRevenueAmounts=orderRevenueRows.filter(record=>{const amount=amountToMinorUnits(record.amount_recognized);return amount===null||amount<=0n});
  const classifiedRevenueRows=orderRevenueRows.filter(record=>record.is_test||record.test_classified_by!=null||record.test_classified_at!=null||record.test_classification_reason!=null);
  const depositValue=order.deposit_amount==null?0:order.deposit_amount;
  const depositAmount=Number(depositValue);
  const depositAmountMinor=amountToMinorUnits(depositValue);
  const depositMinorAmounts=allDepositRows.map(record=>amountToMinorUnits(record.amount_recognized));
  const depositTotalMinor=depositMinorAmounts.every(amount=>amount!==null)?depositMinorAmounts.reduce((sum,amount)=>sum+amount,0n):null;
  const depositReconciliationValid=depositAmountMinor!==null&&(depositAmountMinor===0n?allDepositRows.length===0:depositAmountMinor>0n&&allDepositRows.length>0&&depositMinorAmounts.every(amount=>amount!==null&&amount>0n)&&depositTotalMinor===depositAmountMinor);
  const penaltyCandidatesValid=legacyPenaltyRows.every(record=>{const amount=amountToMinorUnits(record.amount_recognized);return amount!==null&&amount>0n&&(record.notes||'').trim().toLowerCase()==='overdue fee'});
  const completionRevenueWithoutJournal=state.revenue.some(record=>record.order_id===order.id&&record.revenue_type==='earned_revenue'&&record.notes==='Rental completion revenue')&&completionEntries.length===0;
  const orderRecognitionAdjustment=state.recognitionAdjustments.some(row=>row.order_id===order.id);
  const orderDateAdjustments=state.dateAdjustments.filter(row=>revenueIds.has(row.source_id));
  const depositRevenueIds=new Set(allDepositRows.map(record=>record.id));
  const depositJournalEntries=state.journalEntries.filter(entry=>entry.source_type==='rental_advance_receipt'&&depositRevenueIds.has(entry.source_id));
  const orderNumberSearch=String(order.order_number||'').trim().toLowerCase();
  const relatedJournalEntries=state.journalEntries.filter(entry=>entry.source_id===order.id||revenueIds.has(entry.source_id)||(orderNumberSearch&&String(entry.description||'').toLowerCase().includes(orderNumberSearch)));
  const unsupportedJournalEntries=relatedJournalEntries.filter(entry=>!depositJournalEntries.includes(entry));
  const depositJournalsValid=depositJournalEntries.length===0||(depositJournalEntries.length===allDepositRows.length&&allDepositRows.every(record=>{
    const entries=depositJournalEntries.filter(entry=>entry.source_id===record.id);
    if(entries.length!==1)return false;
    const lines=state.journalLines.filter(line=>line.journal_entry_id===entries[0].id);
    const amount=amountToMinorUnits(record.amount_recognized);
    if(amount===null)return false;
    const cashLines=lines.filter(line=>{const account=state.accounts.find(row=>row.id===line.account_id);return account?.account_code==='1101'&&account.is_cash&&amountToMinorUnits(line.debit)===amount&&amountToMinorUnits(line.credit)===0n});
    const liabilityLines=lines.filter(line=>{const account=state.accounts.find(row=>row.id===line.account_id);return account?.account_code==='2101'&&!account.is_cash&&amountToMinorUnits(line.debit)===0n&&amountToMinorUnits(line.credit)===amount});
    return lines.length===2&&cashLines.length===1&&liabilityLines.length===1;
  }));
  const completionAuditValid=rentalCompletionAuditValid(order,completionEntries);
  const hardDeleteBlocked=!canHardDeleteRental()||state.recognitionAdjustmentError||state.dateAdjustmentError||orderRecognitionAdjustment||orderDateAdjustments.length>0||orderPayments.length>0||refunds.length>0||unsupportedRevenueRows.length>0||invalidRevenueAmounts.length>0||classifiedRevenueRows.length>0||!depositReconciliationValid||!penaltyCandidatesValid||completionRevenueWithoutJournal||unsupportedJournalEntries.length>0||!depositJournalsValid||completionEntries.length>0&&!completionAuditValid;
  const financialBlockNotice=hardDeleteBlocked?`<div class="report-note text-amber-400"><b>Hard delete diblokir.</b> Pembayaran/refund aktual, revenue yang tidak didukung atau tidak cocok dengan DP/denda, klasifikasi sebelumnya, jurnal yang tidak didukung, atau data yang gagal diverifikasi harus direkonsiliasi terlebih dahulu.${state.paymentError?'<p class="mt-2">Data pembayaran tidak dapat dimuat.</p>':''}${state.refundError?'<p class="mt-2">Data refund tidak dapat dimuat.</p>':''}${state.financialError?'<p class="mt-2">Data jurnal atau revenue tidak dapat dimuat.</p>':''}${state.auditError?'<p class="mt-2">Audit log tidak dapat diverifikasi.</p>':''}${state.recognitionAdjustmentError?'<p class="mt-2">Antrean koreksi periode tidak dapat diverifikasi.</p>':''}${orderRecognitionAdjustment?'<p class="mt-2">Order memiliki antrean atau audit koreksi periode dan tidak dapat dihapus.</p>':''}${orderPayments.length?'<p class="mt-2">Rental memiliki pembayaran tercatat. Pembayaran dan jurnal Kas/Bank tidak dapat dihapus lewat hard delete; lakukan koreksi akuntansi terpisah.</p>':''}${refunds.length?'<p class="mt-2">Rental memiliki refund tercatat. Rekonsiliasi pergerakan kas melalui koreksi akuntansi.</p>':''}${unsupportedRevenueRows.length?'<p class="mt-2">Ada revenue selain DP legacy atau denda overdue yang didukung oleh atomic RPC.</p>':''}${invalidRevenueAmounts.length?'<p class="mt-2">Semua revenue harus memiliki nominal positif.</p>':''}${classifiedRevenueRows.length?'<p class="mt-2">Revenue sudah diklasifikasikan sebelumnya; migration atomic mengharuskan klasifikasi dan penghapusan berlangsung dalam satu RPC.</p>':''}${!depositReconciliationValid?'<p class="mt-2">Nominal DP harus positif dan total Revenue DP harus sama persis dengan deposit order.</p>':''}${!penaltyCandidatesValid?'<p class="mt-2">Setiap denda harus bertipe overdue_penalty, bercatatan Overdue fee, dan bernominal positif.</p>':''}${completionRevenueWithoutJournal?'<p class="mt-2">Revenue penyelesaian tidak memiliki jurnal completion yang dapat diaudit.</p>':''}${unsupportedJournalEntries.length?'<p class="mt-2">Ada jurnal terkait order yang tidak didukung; rekonsiliasi terlebih dahulu.</p>':''}${!depositJournalsValid?'<p class="mt-2">Jurnal DP harus lengkap, satu per Revenue DP, serta cocok persis dengan Kas/Bank dan liabilitas uang muka.</p>':''}</div>`:'';
  const depositTestConfirmation=Number(order.deposit_amount||0)>0?'<label class="flex gap-2 items-start text-sm"><input id="deleteDepositTestData" type="checkbox" required><span>Saya memastikan DP dan Revenue record terkait hanya data simulasi/salah input, tidak ada penerimaan Kas/Bank aktual, dan bila ada jurnal DP, jurnal tersebut hanya bersumber dari transaksi ini.</span></label>':'';
  const completionAction=completionEntries.length?`<div class="report-note"><b>Jurnal penyelesaian:</b> ${completionEntries.length} entri.<p class="mt-2 text-amber-400">Jurnal penyelesaian tidak didukung oleh RPC atomic hard-delete dan harus direkonsiliasi secara terpisah.</p></div>`:'';
  const equipmentReturnedConfirmation='<label class="flex gap-2 items-start text-sm"><input id="deleteEquipmentReturned" type="checkbox" required><span>Saya memastikan tidak ada unit yang masih digunakan dan seluruh unit yang pernah disewakan telah kembali.</span></label>';
  openModal('Hard Delete — Salah Input / Data Percobaan',`<form id="deleteRentalForm" class="space-y-4"><div class="report-note"><b>Order:</b> ${escapeHtml(order.order_number)}<br><b>Pelanggan:</b> ${escapeHtml(order.customer_name)}<br><b>Nilai transaksi:</b> ${money(order.total_amount)}<br><b>DP/penerimaan tercatat:</b> ${money(receipts)}<br><b>Piutang dari jurnal penyelesaian:</b> ${money(completion?receivable:Math.max(0,Number(order.total_amount)-receipts))}<br><b>Status:</b> ${badge(order.order_status)} · ${canViewRevenue()?badge(order.payment_status):''}<br><b>Revenue records terkait:</b> ${money(revenue)} (${orderRevenueRows.length} baris)<br><b>Pembayaran tercatat:</b> ${money(payments)} (${orderPayments.length} transaksi)<br><b>Jurnal/baris terkait:</b> ${relatedJournalEntries.length}/${journalLines.length}<br><b>Detail rental:</b> ${itemCount} baris<br><br>Tindakan ini menghapus order dan hanya jurnal DP simulasi yang terverifikasi. Master alat, maintenance, chart of accounts, periode, saldo awal, dan jurnal tidak terkait tetap dipertahankan. Tindakan tidak dapat dibatalkan. Pembayaran/refund dan transaksi atau jurnal lain yang tidak didukung harus direkonsiliasi, bukan dihapus. DP dan denda legacy hanya diproses atomik setelah Admin memastikan data tersebut simulasi tanpa pergerakan kas aktual.</div>${financialBlockNotice}${completionAction}<div><label>Ketik nomor pesanan tepat untuk konfirmasi</label><input id="deleteOrderNumber" class="input" required autocomplete="off"></div><div><label>Alasan salah input/penghapusan</label><textarea id="deleteReason" class="input" maxlength="500" required placeholder="Jelaskan mengapa transaksi ini merupakan data percobaan/salah input"></textarea></div><div class="space-y-2"><label class="flex gap-2 items-start text-sm"><input id="deleteTestData" type="checkbox" required><span>Saya memastikan transaksi ini adalah kesalahan input/data percobaan, bukan transaksi bisnis aktual yang sah.</span></label><label class="flex gap-2 items-start text-sm"><input id="deleteNoCash" type="checkbox" required><span>Saya memastikan tidak ada pembayaran atau refund yang benar-benar menyebabkan pergerakan kas/bank di dunia nyata terkait pesanan ini.</span></label>${depositTestConfirmation}${equipmentReturnedConfirmation}<label class="flex gap-2 items-start text-sm"><input id="deleteReportsUnpublished" type="checkbox" required><span>Saya memastikan laporan yang memuat transaksi ini belum diterbitkan sebagai laporan keuangan resmi.</span></label></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Kembali</button><button type="submit" class="btn-danger" disabled>Ya, Hapus</button></div></form>`);
  const deleteForm=$('#deleteRentalForm'),deleteOrderNumber=$('#deleteOrderNumber'),deleteReason=$('#deleteReason'),hardDeleteSubmit=deleteForm.querySelector('button[type="submit"]');
  const validationStatus=document.createElement('p');
  validationStatus.id='deleteValidationStatus';
  validationStatus.className='text-sm text-amber-400';
  hardDeleteSubmit.insertAdjacentElement('beforebegin',validationStatus);
  const updateDeleteButton=()=>{
    deleteOrderNumber.setCustomValidity(deleteOrderNumber.value.trim()===order.order_number?'':'Nomor pesanan harus sama persis.');
    deleteReason.setCustomValidity(deleteReason.value.trim()?'':'Alasan penghapusan wajib diisi.');
    const formValid=deleteForm.checkValidity();
    hardDeleteSubmit.disabled=hardDeleteBlocked||state.hardDeleteInProgress||!formValid;
    validationStatus.textContent=hardDeleteBlocked
      ?'Tidak dapat melanjutkan: periksa alasan blokir finansial/audit di atas. Pembayaran, refund, revenue, atau jurnal yang tidak didukung harus direkonsiliasi.'
      :formValid?'Semua konfirmasi wajib telah diisi.':'Isi nomor order yang tepat, alasan, dan seluruh konfirmasi untuk mengaktifkan tombol.';
  };
  deleteForm.addEventListener('input',updateDeleteButton);
  deleteForm.addEventListener('change',updateDeleteButton);
  updateDeleteButton();
  const refundSummary=document.createElement('p');refundSummary.className='mt-2';refundSummary.innerHTML=`<b>Refund tercatat:</b> ${money(refundTotal)} (${refunds.length} transaksi)`;
  $('#deleteRentalForm .report-note').append(refundSummary);
  $('#deleteRentalForm .report-note').insertAdjacentHTML('afterbegin','<p class="font-bold mb-3">Yakin ingin menghapus rental order ini beserta seluruh transaksi terkait?</p>');
  const summaryNote=$('#deleteRentalForm .report-note');
  if(completionAction)summaryNote.insertAdjacentHTML('afterend',completionAction);
  $('#deleteRentalForm').onsubmit=async event=>{
    event.preventDefault();const form=event.currentTarget,button=form.querySelector('button[type="submit"]');
    if(state.hardDeleteInProgress)return;
    updateDeleteButton();
    if(hardDeleteBlocked){toast('Hard delete diblokir oleh validasi finansial atau audit; lihat alasan yang ditampilkan pada dialog');return}
    if(!form.checkValidity()){form.reportValidity();return}
    state.hardDeleteInProgress=true;
    form.querySelectorAll('button,input,textarea').forEach(control=>{control.disabled=true});
    button.textContent='Menghapus secara atomik...';button.setAttribute('aria-busy','true');
    try{
      const result=await hardDeleteErroneousRentalOrder(order.id,{orderNumber:$('#deleteOrderNumber').value,reason:$('#deleteReason').value,testData:$('#deleteTestData').checked,noCash:$('#deleteNoCash').checked,depositTestData:depositAmount===0||$('#deleteDepositTestData').checked,reportsUnpublished:$('#deleteReportsUnpublished').checked,equipmentReturned:true});
      closeModal();await load();
      const refreshFailed=state.orders.some(row=>row.id===order.id)||state.financialError||state.paymentError||state.refundError||state.auditError;
      toast(refreshFailed?`Order ${result.order_number} berhasil dihapus (audit ${result.audit_log_id}), tetapi refresh data belum dapat diverifikasi. Muat ulang sebelum melanjutkan.`:`Order ${result.order_number} dihapus dan dicatat pada audit log ${result.audit_log_id}`);
    }catch(error){toast(error.message||'Hard delete gagal')}
    finally{
      state.hardDeleteInProgress=false;
      if(button.isConnected){
        form.querySelectorAll('button,input,textarea').forEach(control=>{control.disabled=false});
        button.removeAttribute('aria-busy');
        button.textContent='Ya, Hapus';
        updateDeleteButton();
      }
    }
  };
}
function rentalForm(orderId){
  const order=orderId?state.orders.find(row=>row.id===orderId):null;
  if(orderId&&!canEditRentalBooking(order)){toast('Hanya booking tanpa pembayaran, refund, DP, atau jurnal yang dapat diedit');return}
  const lines=order?state.orderItems.filter(row=>row.order_id===order.id):[];
  const lineMarkup=line=>`<div class="grid grid-cols-12 gap-2"><select class="input col-span-8 rItem" required>${state.items.map(item=>`<option value="${escapeHtml(item.id)}" ${item.id===line?.item_id?'selected':''}>${escapeHtml(item.item_code)} — ${escapeHtml(item.name)} (ready ${item.total_stock-item.rented_stock-item.maintenance_stock})</option>`).join('')}</select><input type="number" min="1" value="${line?.qty||1}" class="input col-span-3 rQty" required><button type="button" class="icon-btn col-span-1" aria-label="Hapus baris peralatan" onclick="this.parentElement.remove();calcRental()">×</button></div>`;
  const initialLines=lines.length?lines.map(lineMarkup).join(''):lineMarkup(null);
  openModal(order?'Edit Rental Booking':'Rental Order Baru',`<form id="rentalForm" class="space-y-4"><div class="grid md:grid-cols-2 gap-4"><div><label>Nama Penyewa / EO</label><input id="rCust" class="input" required value="${escapeHtml(order?.customer_name||'')}"></div><div><label>Nama Event</label><input id="rEvent" class="input" required value="${escapeHtml(order?.event_name||'')}"></div><div><label>Mulai</label><input id="rStart" type="date" class="input" required value="${order?.start_date||today()}"></div><div><label>Selesai</label><input id="rEnd" type="date" class="input" required value="${order?.end_date||today()}"></div></div><div id="rItems" class="space-y-2">${initialLines}</div><button type="button" class="btn-secondary" onclick="addRentalLine()">+ Tambah Peralatan</button><div class="grid md:grid-cols-2 gap-4"><div><label>Deposit / DP</label><input id="rDep" type="number" min="0" step="0.01" value="${order?.deposit_amount||0}" class="input" ${order?'disabled':canViewRevenue()?'':'disabled'}>${order?'<p class="text-xs text-slate-500 mt-1">Edit booking tidak mengubah transaksi deposit.</p>':canViewRevenue()?'<p class="text-xs text-slate-500 mt-1">Masukkan nominal aktual DP yang sudah diterima.</p>':'<p class="text-xs text-slate-500 mt-1">Nominal DP dicatat oleh Admin atau Finance.</p>'}</div>${!order&&canViewRevenue()?`<div><label>Tanggal DP diterima</label><input id="rDepDate" type="date" max="${today()}" value="${today()}" class="input"><p class="text-xs text-slate-500 mt-1">Pilih tanggal penerimaan aktual; tanggal input aplikasi bukan penggantinya.</p>${state.profile?.role==='admin'&&(!sb||!state.transactionDateAuditError)?'<label class="flex items-center gap-2 mt-2"><input id="rDepEstimated" type="checkbox">Tanggal ditetapkan sebagai estimasi Owner</label><textarea id="rDepEstimateReason" class="input mt-2" maxlength="500" placeholder="Alasan / dasar estimasi (wajib bila dicentang)" hidden></textarea>':state.profile?.role==='admin'?'<p class="text-xs text-amber-600 mt-2">Penandaan estimasi menunggu migration audit tanggal transaksi.</p>':''}</div>`:''}<div><label>Total Estimasi</label><div id="rTotal" class="input">Rp 0</div></div></div>${order?'<div><label>Alasan perubahan</label><textarea id="rEditReason" class="input" maxlength="500" required placeholder="Jelaskan koreksi booking"></textarea><p class="text-xs text-slate-500 mt-1">Edit hanya tersedia sebelum rental mulai dan sebelum transaksi finansial dicatat. Perubahan diaudit.</p></div>':''}<div class="flex justify-end"><button type="submit" class="btn-primary">${order?'Simpan Perubahan':'Buat Booking'}</button></div></form>`);
  const form=$('#rentalForm');if(order)form.dataset.orderId=order.id;else form.dataset.idempotencyKey=uid();
  const depositDate=$('#rDepDate');
  if(depositDate){
    const estimated=$('#rDepEstimated'),estimateReason=$('#rDepEstimateReason');
    if(estimated&&estimateReason)estimated.addEventListener('change',()=>{estimateReason.hidden=!estimated.checked;estimateReason.required=estimated.checked});
  }
  ['rStart','rEnd'].forEach(id=>$('#'+id).addEventListener('change',calcRental));$('#rItems').oninput=calcRental;$('#rItems').onchange=calcRental;form.onsubmit=submitRental;calcRental();
}
function addRentalLine(){
  const line=document.createElement('template');line.innerHTML=`<div class="grid grid-cols-12 gap-2"><select class="input col-span-8 rItem" required>${state.items.filter(item=>item.status!=='out_of_service').map(item=>`<option value="${escapeHtml(item.id)}">${escapeHtml(item.item_code)} — ${escapeHtml(item.name)} (ready ${item.total_stock-item.rented_stock-item.maintenance_stock})</option>`).join('')}</select><input type="number" min="1" value="1" class="input col-span-3 rQty" required><button type="button" class="icon-btn col-span-1" aria-label="Hapus baris peralatan" onclick="this.parentElement.remove();calcRental()">×</button></div>`;
  $('#rItems').append(line.content.cloneNode(true));calcRental();
}
function calcRental(){const start=$('#rStart').value,end=$('#rEnd').value,valid=start&&end&&end>=start,s=valid?new Date(`${start}T00:00:00`):null,e=valid?new Date(`${end}T00:00:00`):null,days=valid?Math.floor((e-s)/86400000)+1:0;let total=0;$$('.rItem').forEach((el,i)=>{const x=state.items.find(v=>v.id===el.value),q=+$$('.rQty')[i]?.value||0;total+=(x?.rental_rate_per_day||0)*q*days});$('#rTotal').textContent=canViewRevenue()?money(total):'Dihitung Admin / Finance';return {days,total}}
function overlappingRentalQty(itemId,start,end,excludeOrderId){return state.orders.filter(order=>order.id!==excludeOrderId&&order.order_status==='booked'&&order.start_date<=end&&order.end_date>=start).reduce((sum,order)=>sum+state.orderItems.filter(line=>line.order_id===order.id&&line.item_id===itemId).reduce((qty,line)=>qty+line.qty,0),0)}
async function submitRental(e){
  e.preventDefault();const form=e.currentTarget,button=form.querySelector('button[type="submit"],button:not([type])');if(button)button.disabled=true;
  try{
    const start=$('#rStart').value,end=$('#rEnd').value;
    if(!start||!end||end<start)throw new Error('Tanggal selesai harus sama atau setelah tanggal mulai');
    const {days,total}=calcRental(),selected=$$('.rItem');if(!selected.length)throw new Error('Tambahkan minimal satu peralatan');
    const seen=new Set(),items=selected.map((element,index)=>{
      const item=state.items.find(row=>row.id===element.value),qty=Number($$('.rQty')[index].value);
      if(!item)throw new Error('Peralatan yang dipilih tidak ditemukan');
      if(seen.has(item.id))throw new Error(`Peralatan ${item.name} hanya boleh ditambahkan satu kali`);seen.add(item.id);
      if(!Number.isInteger(qty)||qty<1)throw new Error('Jumlah unit harus minimal 1');
      const available=item.total_stock-item.maintenance_stock-item.rented_stock-overlappingRentalQty(item.id,start,end,form.dataset.orderId);
      if(qty>available)throw new Error(`Stok ${item.name} tidak cukup untuk tanggal tersebut (tersedia ${Math.max(0,available)})`);
      return {item_id:item.id,qty,price_per_day:item.rental_rate_per_day,subtotal:item.rental_rate_per_day*qty*days};
    });
    const customerName=$('#rCust').value.trim(),eventName=$('#rEvent').value.trim();
    if(!customerName||!eventName)throw new Error('Nama penyewa dan event wajib diisi');
    if(form.dataset.orderId){
      const reason=$('#rEditReason').value.trim();if(!reason)throw new Error('Alasan perubahan wajib diisi');
      const result=await editUnprocessedRentalBooking(form.dataset.orderId,{customer_name:customerName,event_name:eventName,start_date:start,end_date:end},items,reason);
      closeModal();await load();toast(`Booking ${result.order_number} berhasil diperbarui`);
    }else{
      const deposit=Number($('#rDep').value);if(!Number.isFinite(deposit)||deposit<0)throw new Error('Deposit tidak boleh negatif');
      const depositReceivedAt=deposit>0?$('#rDepDate')?.value:'';
      if(deposit>0&&(!depositReceivedAt||depositReceivedAt>today()||depositReceivedAt>end))throw new Error('Tanggal penerimaan DP wajib aktual, tidak di masa depan, dan tidak setelah akhir rental; penerimaan setelah rental dicatat sebagai pelunasan');
      const depositEstimated=deposit>0&&$('#rDepEstimated')?.checked===true,depositEstimateReason=$('#rDepEstimateReason')?.value.trim()||'';
      if(depositEstimated&&!depositEstimateReason)throw new Error('Alasan estimasi tanggal DP wajib diisi');
      const order={order_number:'MR-'+new Date().getFullYear()+'-'+String(state.orders.length+1).padStart(4,'0'),customer_name:customerName,event_name:eventName,start_date:start,end_date:end,total_days:days,total_amount:total,deposit_amount:deposit,deposit_received_at:depositReceivedAt||null,payment_status:deposit>=total?'fully_paid':'dp_unearned',order_status:'booked'};
      await createRental(order,items,form.dataset.idempotencyKey,{depositEstimated,depositReason:depositEstimateReason});closeModal();await load();toast('Booking berhasil dibuat');
    }
  }catch(error){toast(error.message||'Booking gagal disimpan')}
  finally{if(button&&button.isConnected)button.disabled=false}
}
function returnForm(id){const o=state.orders.find(x=>x.id===id);if(!o||o.order_status!=='active_rent')return;openModal('Check-in / Pengembalian',`<form id="returnForm" class="space-y-4"><div class="p-3 bg-slate-950 rounded-xl"><b>${o.event_name}</b><p class="text-xs text-slate-500">${fmtDate(o.start_date)} — ${fmtDate(o.end_date)}</p></div><div><label>Denda Keterlambatan</label><input id="overdue" type="number" value="0" min="0" class="input" ${canViewRevenue()?'':'disabled'}>${canViewRevenue()?'':'<p class="text-xs text-slate-500 mt-1">Denda dicatat oleh Admin atau Finance.</p>'}</div><div><label>Klaim Kerusakan</label><input id="damage" type="number" value="${o.damage_claim_amount||0}" min="0" class="input"></div><button class="btn-primary w-full">Selesaikan & Kembalikan Stok</button></form>`);$('#returnForm').onsubmit=async e=>{e.preventDefault();const button=e.currentTarget.querySelector('button');button.disabled=true;try{const penalty=Number($('#overdue').value),damage=Number($('#damage').value);if(!Number.isFinite(penalty)||penalty<0||!Number.isFinite(damage)||damage<0)throw new Error('Denda dan klaim kerusakan tidak boleh negatif');await setRentalOrderStatus(o.id,'completed',penalty,damage);closeModal();await load();toast('Check-in selesai')}catch(error){toast(error.message||'Check-in gagal diproses')}finally{if(button.isConnected)button.disabled=false}}}
async function changeRentalStatus(id,status){if(status==='cancelled'&&!confirm('Batalkan booking ini? DP yang sudah dicatat harus diselesaikan terlebih dahulu.'))return;try{await setRentalOrderStatus(id,status);await load();toast(status==='active_rent'?'Rental dimulai':status==='cancelled'?'Booking dibatalkan':'Status rental diperbarui')}catch(error){toast(error.message||'Status rental gagal diperbarui')}}
function renderMaintenance(){
  const {start,end}=dashboardRange();
  const cost=state.maint.filter(x=>x.status==='completed'&&x.completion_date&&x.completion_date>=start&&x.completion_date<=end).reduce((sum,x)=>sum+Number(x.cost||0),0);
  const active=state.maint.filter(x=>x.status==='in_progress').reduce((sum,x)=>sum+x.units,0);
  const ready=state.items.reduce((sum,x)=>sum+x.total_stock-x.rented_stock-x.maintenance_stock,0);
  const actionHeader=canManageMaintenance()?'Aksi':'';
  $('#page-maintenance').innerHTML=`<div class="grid-auto mb-5"><div class="metric"><span class="kicker">Biaya Maintenance dalam Filter Aktif</span><div class="value">${money(cost)}</div><span class="text-xs text-slate-500">tiket selesai</span></div><div class="metric"><span class="kicker">Unit Sedang Servis</span><div class="value">${active}</div></div><div class="metric"><span class="kicker">Unit Siap Sewa</span><div class="value">${ready}</div></div></div><div class="flex justify-between items-center mb-5"><div><h3 class="text-xl font-bold">Maintenance Tickets</h3><p class="text-xs text-slate-500">Batalkan pekerjaan yang belum selesai; hapus permanen hanya untuk salah input/data percobaan.</p></div>${canManageMaintenance()?'<button class="btn-primary" onclick="maintenanceForm()">+ Tiket</button>':''}</div><div class="table-wrap"><table class="data-table"><thead><tr><th>ID</th><th>Alat</th><th>Jenis</th><th>Ticket</th><th>Jadwal</th><th>Selesai aktual</th><th>Unit</th><th>Cost</th><th>Teknisi</th><th>Status</th><th>Tanggal pencatatan</th>${actionHeader?'<th>Aksi</th>':''}</tr></thead><tbody>${state.maint.map(x=>{const it=state.items.find(v=>v.id===x.item_id);const activeStatus=['scheduled','in_progress'].includes(x.status);return `<tr><td class="font-mono text-xs">${escapeHtml(x.id)}</td><td>${escapeHtml(it?.name||'-')}</td><td>${escapeHtml(x.maintenance_type)}</td><td><b>${escapeHtml(x.title)}</b><br><span class="text-slate-500">${escapeHtml(x.description||'')}</span></td><td>${fmtDate(x.scheduled_date)}</td><td>${x.completion_date?fmtDate(x.completion_date):'-'}${x.completion_date_is_estimated?'<span class="badge badge-amber ml-2">Estimasi Owner</span>':''}</td><td>${x.units}</td><td>${money(x.cost)}</td><td>${escapeHtml(x.technician_name||'-')}</td><td>${badge(x.status)}</td><td>${x.created_at?escapeHtml(String(x.created_at).slice(0,19).replace('T',' ')):'-'}</td>${actionHeader?`<td><div class="flex flex-wrap gap-2">${canManageMaintenance()&&activeStatus?`<select class="input text-xs" onchange="changeMaint('${x.id}',this.value)"><option value="scheduled" ${x.status==='scheduled'?'selected':''}>scheduled</option><option value="in_progress" ${x.status==='in_progress'?'selected':''}>in_progress</option><option value="completed">completed</option></select><button class="btn-secondary text-xs" onclick="confirmCancelMaintenance('${x.id}')">Batalkan</button>`:''}${state.profile?.role==='admin'?`<button class="btn-danger text-xs" onclick="confirmDeleteMaintenance('${x.id}')">Hapus Salah Input</button>`:''}</div></td>`:''}</tr>`}).join('')}</tbody></table></div>${state.profile?.role==='admin'?renderMaintenanceAuditLog():''}`
}
function renderCompletedMaintenanceCancelButtons(){
  if(!canManageMaintenance())return;
  const description=$('#page-maintenance h3')?.nextElementSibling;
  if(description)description.textContent='Batalkan tiket bila pekerjaan dihentikan; biaya dan jurnal yang sudah terjadi tetap dipertahankan.';
  state.maint.filter(ticket=>ticket.status==='completed').forEach(ticket=>{
    const row=[...$('#page-maintenance tbody').rows].find(candidate=>candidate.cells[0]?.textContent===String(ticket.id));
    const actions=row?.cells[row.cells.length-1]?.firstElementChild;
    if(!actions)return;
    if(!actions.textContent.includes('Batalkan')){
      const cancel=document.createElement('button');
      cancel.type='button';cancel.className='btn-secondary text-xs';cancel.textContent='Batalkan';
      cancel.addEventListener('click',()=>confirmCancelMaintenance(ticket.id));
      actions.append(cancel);
    }
    if(state.profile?.role==='admin'&&sb&&state.transactionDatePolicyReady&&!state.transactionDateAuditError&&!actions.querySelector('[data-maintenance-date-edit]')){
      const edit=document.createElement('button');
      edit.type='button';edit.className='btn-secondary text-xs';edit.textContent='Koreksi Tanggal';
      edit.dataset.maintenanceDateEdit='true';
      edit.addEventListener('click',()=>openTransactionDateEditor('maintenance',ticket.id));
      actions.append(edit);
    }
  });
}
function maintenanceForm(){if(!canManageMaintenance()){toast('Akses maintenance hanya Admin dan Crew Technician');return}const opts=state.items.map(x=>`<option value="${x.id}">${x.item_code} — ${x.name}</option>`).join('');openModal('Tiket Pemeliharaan',`<form id="maintForm" class="grid md:grid-cols-2 gap-4"><div><label>Alat Event</label><select id="mItem" class="input" required>${opts}</select></div><div><label>Jenis</label><select id="mType" class="input"><option value="post_event_check">Pengecekan Pasca-Event</option><option value="damage_repair">Perbaikan Kerusakan</option><option value="preventive">Perawatan Rutin</option></select></div><div><label>Judul</label><input id="mTitle" class="input" required></div><div><label>Jadwal</label><input id="mDate" type="date" class="input" required value="${today()}"></div><div><label>Biaya (diakui saat tiket selesai)</label><input id="mCost" type="number" min="0" value="0" class="input" required></div><div><label>Unit</label><input id="mUnits" type="number" min="1" value="1" class="input" required></div><div><label>Teknisi/Kru</label><input id="mTech" class="input"></div><div class="md:col-span-2"><label>Deskripsi</label><textarea id="mDesc" class="input" rows="3"></textarea></div><div class="md:col-span-2 flex justify-end"><button class="btn-primary">Simpan Tiket</button></div></form>`);$('#maintForm').onsubmit=async e=>{e.preventDefault();const button=e.currentTarget.querySelector('button');button.disabled=true;try{await createMaintenanceTicket({item_id:$('#mItem').value,maintenance_type:$('#mType').value,title:$('#mTitle').value.trim(),description:$('#mDesc').value,scheduled_date:$('#mDate').value,cost:Number($('#mCost').value),technician_name:$('#mTech').value,units:Number($('#mUnits').value)});closeModal();await load();toast('Tiket maintenance dibuat')}catch(error){toast(error.message||'Tiket maintenance gagal dibuat')}finally{if(button.isConnected)button.disabled=false}}}
function transactionDateButton(sourceType,sourceId){
  return state.profile?.role==='admin'&&sb&&state.transactionDatePolicyReady&&!state.transactionDateAuditError
    ?`<button class="btn-secondary text-xs" type="button" onclick="openTransactionDateEditor('${sourceType}','${escapeHtml(sourceId)}')">Koreksi Tanggal</button>`
    :'';
}
function openTransactionDateEditor(sourceType,sourceId){
  if(state.profile?.role!=='admin'||!sb||!state.transactionDatePolicyReady){toast('Koreksi tanggal transaksi belum tersedia pada backend yang aktif');return}
  const sources={
    deposit:state.revenue.find(row=>row.id===sourceId&&['unearned_revenue','earned_revenue'].includes(row.revenue_type)),
    penalty:state.revenue.find(row=>row.id===sourceId&&row.revenue_type==='overdue_penalty'),
    settlement:state.rentalPayments.find(row=>row.id===sourceId&&!row.is_test),
    refund:state.rentalRefunds.find(row=>row.id===sourceId),
    maintenance:state.maint.find(row=>row.id===sourceId&&row.status==='completed')
  };
  const source=sources[sourceType],date=source?.transaction_date||source?.paid_at||source?.refunded_at||source?.completion_date;
  const estimated=Boolean(source?.transaction_date_is_estimated||source?.paid_at_is_estimated||source?.refunded_at_is_estimated||source?.completion_date_is_estimated);
  const reason=source?.transaction_date_estimate_reason||source?.paid_at_estimate_reason||source?.refunded_at_estimate_reason||source?.completion_date_estimate_reason||'';
  if(!source||!date){toast('Sumber transaksi tidak ditemukan atau belum dapat dikoreksi');return}
  openModal('Koreksi Tanggal Transaksi',`<form id="transactionDateForm" class="space-y-4"><div class="report-note">Tanggal lama: ${fmtDate(date)}. Tanggal pencatatan sistem tidak berubah. Pendapatan rental tetap mengikuti tanggal akhir jasa. Jika tanggal merupakan estimasi, tandai sebagai Estimasi Owner.</div><div><label>Tanggal transaksi aktual</label><input id="transactionDateValue" type="date" max="${today()}" value="${escapeHtml(date)}" class="input" required></div><label class="flex items-center gap-2"><input id="transactionDateEstimated" type="checkbox" ${estimated?'checked':''}>Estimasi Owner</label><div><label>Alasan perubahan / dasar estimasi (wajib)</label><textarea id="transactionDateReason" class="input" maxlength="500" required>${escapeHtml(reason)}</textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn-primary">Simpan Koreksi</button></div></form>`);
  const checkbox=$('#transactionDateEstimated'),reasonInput=$('#transactionDateReason');
  $('#transactionDateForm').onsubmit=async event=>{
    event.preventDefault();
    const form=event.currentTarget,button=form.querySelector('button[type="submit"]'),newDate=$('#transactionDateValue').value,isEstimated=checkbox.checked,reasonText=reasonInput.value.trim();
    button.disabled=true;
    try{
      if(!newDate)throw new Error('Tanggal transaksi wajib diisi');
      if(!reasonText)throw new Error('Alasan perubahan tanggal wajib diisi');
      const result=await updateRentalTransactionDate(sourceType,sourceId,newDate,isEstimated,reasonText);
      closeModal();await load();toast(result?.adjustment_required?'Permintaan koreksi dicatat; menunggu persetujuan Finance dan posting Finance berbeda pengguna':'Tanggal dan jurnal pada periode terbuka diperbarui secara atomik serta diaudit');
    }catch(error){toast(error.message||'Koreksi tanggal transaksi gagal')}
    finally{if(button.isConnected)button.disabled=false}
  };
}
function openTransactionDateAdjustment(auditLogId){
  if(state.transactionDateAdjustmentError){toast('Antrean koreksi belum dapat diverifikasi');return}
  const adjustment=state.transactionDateAdjustments.find(row=>row.audit_log_id===auditLogId);
  if(!adjustment){toast('Permintaan koreksi tidak ditemukan');return}
  const todayDate=today();
  if(adjustment.status==='pending_approval'&&state.profile?.role==='finance'){
    openModal('Persetujuan Finance — Koreksi Periode Tertutup',`<form id="transactionDateAdjustmentForm" class="space-y-4"><div class="report-note">Finance yang bukan pengaju Admin memvalidasi tanggal ekonomi dan memilih tanggal posting pada periode terbuka. Jurnal asli serta snapshot resmi tidak diubah. Finance lain harus mem-posting setelah persetujuan.</div><div><label>Tanggal pemrosesan pada periode terbuka</label><input id="transactionDateAdjustmentDate" type="date" max="${todayDate}" value="${todayDate}" class="input" required></div><div><label>Alasan persetujuan</label><textarea id="transactionDateAdjustmentReason" class="input" maxlength="500" required></textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn-primary">Setujui Koreksi</button></div></form>`);
    $('#transactionDateAdjustmentForm').onsubmit=async event=>{
      event.preventDefault();const form=event.currentTarget,button=form.querySelector('button[type="submit"]');button.disabled=true;
      try{await approveRentalTransactionDateAdjustment(auditLogId,$('#transactionDateAdjustmentDate').value,$('#transactionDateAdjustmentReason').value.trim());closeModal();await load();toast('Persetujuan tercatat; koreksi menunggu Finance yang berbeda akun')}
      catch(error){toast(error.message||'Persetujuan koreksi gagal')}
      finally{if(button.isConnected)button.disabled=false}
    };
    return;
  }
  if(adjustment.status==='approved'&&state.profile?.role==='finance'&&adjustment.approved_by!==state.profile?.id){
    openModal('Posting Koreksi yang Disetujui',`<form id="transactionDateAdjustmentForm" class="space-y-4"><div class="report-note">Finance lain telah menyetujui koreksi ini. Anda harus menjadi Finance berbeda dari pengaju dan approver. Jurnal as-issued tetap utuh; tanggal efektif diterapkan ke basis as-adjusted.</div><div><label>Tanggal periode penyesuaian yang disetujui</label><input id="transactionDateAdjustmentDate" type="date" value="${escapeHtml(adjustment.adjustment_date)}" readonly class="input"></div><div><label>Catatan posting Finance</label><textarea id="transactionDateAdjustmentReason" class="input" maxlength="500" required></textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn-primary">Posting Koreksi</button></div></form>`);
    $('#transactionDateAdjustmentForm').onsubmit=async event=>{
      event.preventDefault();const form=event.currentTarget,button=form.querySelector('button[type="submit"]');button.disabled=true;
      try{await postRentalTransactionDateAdjustment(auditLogId,adjustment.adjustment_date,$('#transactionDateAdjustmentReason').value.trim());closeModal();await load();toast('Tanggal diterapkan ke basis as-adjusted; jurnal resmi tidak diubah')}
      catch(error){toast(error.message||'Penerapan koreksi gagal')}
      finally{if(button.isConnected)button.disabled=false}
    };
    return;
  }
  toast(adjustment.status==='pending_approval'?'Permintaan menunggu persetujuan Finance':adjustment.status==='approved'?'Permintaan menunggu Finance berbeda pengguna untuk posting':`Koreksi berstatus ${adjustment.status}`);
}
function reconfirmLegacyTransactionDateAdjustment(auditLogId){
  if(state.profile?.role!=='admin'){toast('Hanya Admin yang dapat mengonfirmasi ulang permintaan lama');return}
  openModal('Konfirmasi Ulang Permintaan Lama',`<form id="reconfirmTransactionDateAdjustmentForm" class="space-y-4"><p class="report-note">Permintaan lama tidak memiliki identitas Admin pengaju yang dapat diverifikasi. Konfirmasi ini mencatat Admin saat ini sebagai pengaju tanpa mengubah tanggal sumber atau jurnal.</p><div><label>Alasan konfirmasi ulang</label><textarea id="reconfirmTransactionDateAdjustmentReason" class="input" maxlength="500" required></textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn-primary">Konfirmasi sebagai Admin</button></div></form>`);
  $('#reconfirmTransactionDateAdjustmentForm').onsubmit=async event=>{
    event.preventDefault();const button=event.currentTarget.querySelector('button[type="submit"]');button.disabled=true;
    try{await reRequestRentalTransactionDateAdjustment(auditLogId,$('#reconfirmTransactionDateAdjustmentReason').value.trim());closeModal();await load();toast('Permintaan lama dikonfirmasi Admin dan menunggu persetujuan Finance')}
    catch(error){toast(error.message||'Konfirmasi ulang gagal')}
    finally{if(button.isConnected)button.disabled=false}
  };
}
function rejectTransactionDateAdjustment(auditLogId){
  if(state.profile?.role!=='finance'){toast('Hanya Finance yang dapat menolak koreksi');return}
  openModal('Tolak Permintaan Koreksi',`<form id="rejectTransactionDateAdjustmentForm" class="space-y-4"><p class="report-note">Penolakan tidak mengubah tanggal transaksi, jurnal, maupun laporan. Riwayat permintaan dan alasan penolakan tetap tercatat.</p><div><label>Alasan penolakan</label><textarea id="transactionDateRejectionReason" class="input" maxlength="500" required></textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn-primary">Tolak Permintaan</button></div></form>`);
  $('#rejectTransactionDateAdjustmentForm').onsubmit=async event=>{event.preventDefault();const button=event.currentTarget.querySelector('button[type="submit"]');button.disabled=true;try{await rejectRentalTransactionDateAdjustment(auditLogId,$('#transactionDateRejectionReason').value.trim());closeModal();await load();toast('Permintaan ditolak dan alasan dicatat')}catch(error){toast(error.message||'Penolakan gagal')}finally{if(button.isConnected)button.disabled=false}};
}
async function changeMaint(id,status){
  const maintenance=state.maint.find(row=>row.id===id);
  if(!maintenance)return;
  if(status!=='completed'){
    try{await setMaintenanceStatus(maintenance,status);await load();toast('Status maintenance diperbarui')}
    catch(error){renderMaintenance();toast(error.message||'Status maintenance gagal diperbarui')}
    return;
  }
  openModal('Selesaikan Maintenance',`<form id="completeMaintenanceForm" class="space-y-4"><p class="report-note">Masukkan tanggal pekerjaan benar-benar selesai. Tanggal pencatatan sistem tetap tersimpan terpisah.</p><div><label for="maintenanceCompletionDate">Tanggal selesai aktual</label><input id="maintenanceCompletionDate" type="date" class="input" max="${today()}" value="${today()}" required>${state.profile?.role==='admin'?'<label class="flex items-center gap-2 mt-2"><input id="maintenanceCompletionEstimated" type="checkbox">Tanggal ditetapkan sebagai estimasi Owner</label><textarea id="maintenanceCompletionEstimateReason" class="input mt-2" maxlength="500" placeholder="Alasan / dasar estimasi (wajib bila dicentang)" hidden></textarea>':''}</div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal();renderMaintenance()">Batal</button><button type="submit" class="btn-primary">Simpan Selesai</button></div></form>`);
  const completionEstimated=$('#maintenanceCompletionEstimated'),completionEstimateReason=$('#maintenanceCompletionEstimateReason');
  if(completionEstimated&&completionEstimateReason)completionEstimated.addEventListener('change',()=>{completionEstimateReason.hidden=!completionEstimated.checked;completionEstimateReason.required=completionEstimated.checked});
  $('#completeMaintenanceForm').onsubmit=async event=>{
    event.preventDefault();
    const form=event.currentTarget,button=form.querySelector('button[type="submit"]');
    button.disabled=true;
    try{
      const completionDate=$('#maintenanceCompletionDate').value;
      if(!completionDate||completionDate>today())throw new Error('Tanggal penyelesaian wajib diisi dan tidak boleh di masa depan');
      const estimated=$('#maintenanceCompletionEstimated')?.checked===true;
      const reason=$('#maintenanceCompletionEstimateReason')?.value.trim()||'';
      if(estimated&&!reason)throw new Error('Alasan estimasi tanggal maintenance wajib diisi');
      await setMaintenanceStatus(maintenance,status,completionDate,{estimated,reason});
      closeModal();await load();toast('Maintenance selesai pada tanggal transaksi yang dicatat');
    }catch(error){toast(error.message||'Status maintenance gagal diperbarui')}
    finally{if(button.isConnected)button.disabled=false}
  };
}
function renderMaintenanceAuditLog(){if(state.maintenanceAuditError)return '<div class="report-note mt-5">Log audit maintenance belum tersedia. Terapkan migration 20261104130000_maintenance_cancel_and_test_delete.sql.</div>';if(!state.maintenanceAudit.length)return '';return `<div class="panel p-5 mt-5"><h3 class="font-bold mb-3">Riwayat Pembatalan & Penghapusan Maintenance</h3><div class="table-wrap"><table class="data-table"><thead><tr><th>Waktu</th><th>ID Tiket</th><th>Alat</th><th>Aksi</th><th>Status Asal</th><th>Biaya</th><th>Alasan</th><th>Aktor</th><th>Ringkasan</th></tr></thead><tbody>${state.maintenanceAudit.map(entry=>`<tr><td>${fmtDate(String(entry.occurred_at||'').slice(0,10))}</td><td class="font-mono text-xs">${escapeHtml(entry.maintenance_id)}</td><td>${escapeHtml(entry.item_name)}</td><td>${escapeHtml(entry.action)}</td><td>${badge(entry.previous_status)}</td><td>${money(entry.cost)}</td><td>${escapeHtml(entry.reason)}</td><td>${escapeHtml(entry.actor_id||'-')}</td><td>${escapeHtml(JSON.stringify(entry.financial_summary||{}))}</td></tr>`).join('')}</tbody></table></div></div>`}
function confirmCancelMaintenance(maintenanceId){const ticket=state.maint.find(row=>row.id===maintenanceId);if(!ticket)return;if(!['scheduled','in_progress','completed'].includes(ticket.status)){toast('Tiket maintenance ini tidak dapat dibatalkan');return}const item=state.items.find(row=>row.id===ticket.item_id);const released=ticket.status==='in_progress'?Number(ticket.units||1):0;openModal('Konfirmasi Pembatalan Maintenance',`<form id="cancelMaintenanceForm" class="space-y-4"><div class="report-note"><b>ID tiket:</b> ${escapeHtml(ticket.id)}<br><b>Peralatan:</b> ${escapeHtml(item?.name||'-')}<br><b>Pekerjaan:</b> ${escapeHtml(ticket.title)} · ${escapeHtml(ticket.maintenance_type)}<br><b>Jadwal:</b> ${fmtDate(ticket.scheduled_date)}<br><b>Status:</b> ${badge(ticket.status)}<br><b>Biaya tercatat:</b> ${money(ticket.cost)}<br><b>Dampak:</b> Tiket tetap tersimpan dalam histori. ${released?`${released} unit aktif maintenance dilepas; stok sewa dan tiket lain tidak diubah.`:'Tidak ada unit yang sedang diblokir oleh tiket ini.'} Biaya dan jurnal yang sudah terjadi tetap tercatat; pembatalan tidak menghapusnya.</div><div><label>Alasan pembatalan</label><textarea id="cancelMaintenanceReason" class="input" maxlength="500" required></textarea></div><div><label>Ketik ID tiket untuk konfirmasi</label><input id="cancelMaintenanceId" class="input" required autocomplete="off"></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Kembali</button><button type="submit" class="btn-primary">Konfirmasi Pembatalan</button></div></form>`);$('#cancelMaintenanceForm').onsubmit=async event=>{event.preventDefault();const button=event.currentTarget.querySelector('button[type="submit"]');button.disabled=true;try{if($('#cancelMaintenanceId').value.trim()!==ticket.id)throw new Error('Konfirmasi ID maintenance tidak cocok');await cancelMaintenanceTicket(ticket.id,$('#cancelMaintenanceReason').value,$('#cancelMaintenanceId').value);closeModal();await load();toast('Maintenance dibatalkan dan dicatat pada audit log')}catch(error){toast(error.message||'Pembatalan maintenance gagal')}finally{if(button.isConnected)button.disabled=false}}}
function confirmDeleteMaintenance(maintenanceId){if(state.profile?.role!=='admin'){toast('Hard delete maintenance hanya tersedia untuk Admin');return}const ticket=state.maint.find(row=>row.id===maintenanceId);if(!ticket)return;const item=state.items.find(row=>row.id===ticket.item_id);const journals=state.journalEntries.filter(entry=>entry.source_id===ticket.id),lines=state.journalLines.filter(line=>journals.some(entry=>entry.id===line.journal_entry_id)),released=ticket.status==='in_progress'?Number(ticket.units||1):0;openModal('Hard Delete — Maintenance Salah Input',`<form id="deleteMaintenanceForm" class="space-y-4"><div class="report-note"><b>ID tiket:</b> ${escapeHtml(ticket.id)}<br><b>Peralatan:</b> ${escapeHtml(item?.name||'-')}<br><b>Jenis/pekerjaan:</b> ${escapeHtml(ticket.maintenance_type)} · ${escapeHtml(ticket.title)}<br><b>Tanggal:</b> ${fmtDate(ticket.scheduled_date)}<br><b>Status:</b> ${badge(ticket.status)}<br><b>Biaya:</b> ${money(ticket.cost)}<br><b>Status pembayaran:</b> Tidak dilacak terpisah; jurnal penyelesaian mencatat beban dan utang, bukan pembayaran.<br><b>Jurnal/baris yang terdeteksi:</b> ${journals.length}/${lines.length}<br><b>Dampak inventory:</b> ${released} unit akan dilepas jika tiket masih in-progress. Tiket maintenance lain dan stok sewa tidak diubah.<br><b>Dampak laporan:</b> ${journals.length?`Jurnal biaya/utang langsung bersumber dari tiket ini beserta ${lines.length} barisnya akan dihapus.`:'Tidak ada jurnal bersumber dari tiket ini.'} Data audit akan tetap tersimpan terpisah.<br><br>Tindakan hanya untuk data percobaan/salah input yang tidak merepresentasikan biaya atau kewajiban aktual, tanpa kas benar-benar bergerak dan laporan resmi yang telah diterbitkan.</div><div><label>Ketik ID tiket tepat untuk konfirmasi</label><input id="deleteMaintenanceId" class="input" required autocomplete="off"></div><div><label>Alasan penghapusan</label><textarea id="deleteMaintenanceReason" class="input" maxlength="500" required></textarea></div><div class="space-y-2"><label class="flex gap-2 items-start text-sm"><input id="deleteMaintenanceTestData" type="checkbox" required><span>Saya memastikan tiket ini adalah salah input/data percobaan, bukan pekerjaan atau biaya aktual.</span></label><label class="flex gap-2 items-start text-sm"><input id="deleteMaintenanceNoCost" type="checkbox" required><span>Saya memastikan tidak ada biaya aktual atau utang sah yang harus dipertahankan.</span></label><label class="flex gap-2 items-start text-sm"><input id="deleteMaintenanceNoCash" type="checkbox" required><span>Saya memastikan tidak ada pembayaran/pengeluaran kas atau bank aktual terkait tiket.</span></label><label class="flex gap-2 items-start text-sm"><input id="deleteMaintenanceNoReports" type="checkbox" required><span>Saya memastikan laporan resmi yang memuat transaksi ini belum diterbitkan.</span></label></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Kembali</button><button type="submit" class="btn-danger">Konfirmasi Hard Delete</button></div></form>`);$('#deleteMaintenanceForm').onsubmit=async event=>{event.preventDefault();const form=event.currentTarget,button=form.querySelector('button[type="submit"]');button.disabled=true;try{const result=await hardDeleteErroneousMaintenanceTicket(ticket.id,{maintenanceId:$('#deleteMaintenanceId').value,reason:$('#deleteMaintenanceReason').value,testData:$('#deleteMaintenanceTestData').checked,noActualCostOrPayable:$('#deleteMaintenanceNoCost').checked,noCash:$('#deleteMaintenanceNoCash').checked,reportsUnpublished:$('#deleteMaintenanceNoReports').checked});closeModal();await load();toast(`Maintenance dihapus dan dicatat pada audit log ${result.audit_log_id}`)}catch(error){toast(error.message||'Hard delete maintenance gagal')}finally{if(button.isConnected)button.disabled=false}}}
function renderRevenue(){
  if(state.financialError){
    const hint=/rental_payments/i.test(state.financialError.message||'')?'Terapkan migration 20261104090000_rental_payments.sql setelah migration lainnya.':'Periksa migration hardening, accounting, sinkronisasi ledger, dan schema cache Supabase, lalu coba muat ulang.';
    $('#page-revenue').innerHTML=`<div class="panel p-5"><h3 class="font-bold">Revenue Ledger belum dapat dimuat</h3><p class="text-sm text-slate-500 mt-2">${escapeHtml(state.financialError.message||'RPC finansial Supabase tidak dapat dipanggil.')}</p><p class="text-sm text-amber-400 mt-3">${hint}</p><button class="btn-secondary mt-4" onclick="load()">Coba Lagi</button></div>`;
    return;
  }
  const paymentAction=canViewRevenue()&&!state.paymentError?'<button class="btn-primary" onclick="rentalPaymentForm()">+ Catat Pembayaran</button>':'';
  const pendingAdjustments=state.recognitionAdjustments.filter(row=>row.status==='pending');
  const postedAdjustments=state.recognitionAdjustments.filter(row=>row.status==='posted');
  const pendingAdjustmentMarkup=pendingAdjustments.length
    ?`<div class="panel p-5 mt-5"><h4 class="font-bold">Pengakuan Rental Menunggu Koreksi Periode</h4><p class="text-xs text-slate-500 mt-1">Periode tanggal akhir rental sudah tutup. Admin mengajukan permintaan; Finance menyetujui dan Finance berbeda pengguna mem-posting.</p><div class="table-wrap mt-3"><table class="data-table"><thead><tr><th>Order</th><th>Tanggal jasa</th><th>Nilai kontrak</th><th>Aksi</th></tr></thead><tbody>${pendingAdjustments.map(row=>{const requested=state.transactionDateAdjustments.some(queue=>queue.source_type==='rental_completion'&&queue.source_id===row.order_id&&['pending_approval','approved','posted'].includes(queue.status));return `<tr><td>${escapeHtml(row.order_number)}</td><td>${fmtDate(row.service_end_date)}</td><td>${money(row.total_amount)}</td><td>${requested?'Permintaan sudah masuk':state.profile?.role==='admin'?`<button class="btn-secondary text-xs" onclick="openRentalRecognitionAdjustment('${row.id}')">Ajukan koreksi</button>`:'Menunggu permintaan Admin'}</td></tr>`}).join('')}</tbody></table></div></div>`
    :'';
  const postedAdjustmentMarkup=postedAdjustments.length
    ?`<div class="panel p-5 mt-5"><h4 class="font-bold">Riwayat Koreksi Pengakuan Periode</h4><div class="table-wrap mt-3"><table class="data-table"><thead><tr><th>Order</th><th>Tanggal jasa</th><th>Tanggal posting</th><th>Alasan</th><th>Diposting oleh</th><th>Jurnal</th></tr></thead><tbody>${postedAdjustments.map(row=>`<tr><td>${escapeHtml(row.order_number)}</td><td>${fmtDate(row.service_end_date)}</td><td>${fmtDate(row.adjustment_date)}<small class="block text-slate-500">${fmtDate(String(row.posted_at||'').slice(0,10))}</small></td><td>${escapeHtml(row.adjustment_reason)}</td><td class="font-mono text-xs">${escapeHtml(row.posted_by||'-')}</td><td class="font-mono text-xs">${escapeHtml(row.journal_entry_id)}</td></tr>`).join('')}</tbody></table></div></div>`
    :'';
  const adjustmentSection=state.recognitionAdjustmentError
    ?`<div class="report-note mt-5">Antrean koreksi periode tidak dapat diverifikasi. Terapkan migration lokal 20261104240000_rental_transaction_period_policy.sql dan muat ulang sebelum melakukan koreksi.</div>`
    :pendingAdjustmentMarkup+postedAdjustmentMarkup;
  const dateAdjustmentSection=state.dateAdjustmentError
    ?`<div class="report-note mt-5">Audit perbedaan tanggal transaksi dan tanggal posting belum dapat diverifikasi.</div>`
    :state.dateAdjustments.length
      ?`<div class="panel p-5 mt-5"><h4 class="font-bold">Audit Permintaan / Penerapan Koreksi Periode</h4><p class="text-xs text-slate-500 mt-1">Baris pending adalah permintaan audit, bukan koreksi yang sudah aktif. Jurnal resmi tertutup/terbit tetap tidak berubah.</p><div class="table-wrap mt-3"><table class="data-table"><thead><tr><th>Sumber</th><th>Tanggal ekonomi diminta</th><th>Tanggal jurnal awal</th><th>Status</th><th>Alasan</th><th>Aktor / waktu</th></tr></thead><tbody>${state.dateAdjustments.map(row=>{const queue=state.transactionDateAdjustments.find(item=>item.source_type===row.source_type&&item.source_id===row.source_id);const status=queue?.status||'Legacy audit';return `<tr><td>${escapeHtml(row.source_type)} · ${escapeHtml(row.source_id)}</td><td>${fmtDate(row.transaction_date)}</td><td>${fmtDate(row.accounting_date)}</td><td>${escapeHtml(status)}</td><td>${escapeHtml(row.reason)}</td><td class="font-mono text-xs">${escapeHtml(row.actor_id||'-')}<small class="block text-slate-500">${fmtDate(String(row.created_at||'').slice(0,10))}</small></td></tr>`}).join('')}</tbody></table></div></div>`
      :'';
  const pendingDateAdjustments=state.transactionDateAdjustments.filter(row=>['pending_approval','approved'].includes(row.status));
  const transactionDateAdjustmentSection=state.transactionDateAdjustmentError
    ?'<div class="report-note mt-5">Antrean jurnal penyesuaian transaksi belum dapat diverifikasi. Migration kebijakan tanggal umum mungkin belum diterapkan.</div>'
    :state.transactionDateAdjustments.length
      ?`<div class="panel p-5 mt-5"><h4 class="font-bold">Koreksi Tanggal Periode Tertutup</h4><p class="text-xs text-slate-500 mt-1">Admin mengajukan koreksi; Finance menyetujui dan Finance berbeda pengguna mem-posting. Jurnal sumber dan snapshot as-issued tetap immutable. Koreksi tanggal murni mengubah basis as-adjusted tanpa membuat jurnal debit/kredit yang saling meniadakan.</p>${pendingDateAdjustments.length?`<p class="text-sm text-amber-600 mt-3">${pendingDateAdjustments.length} koreksi menunggu konfirmasi, persetujuan, atau penerapan.</p>`:''}<div class="table-wrap mt-3"><table class="data-table"><thead><tr><th>Sumber</th><th>Tanggal ekonomi</th><th>Tanggal jurnal awal</th><th>Tanggal pemrosesan</th><th>Status / audit</th><th>Aksi</th></tr></thead><tbody>${state.transactionDateAdjustments.map(row=>{const audit=state.transactionDateAudit.find(item=>item.id===row.audit_log_id);const action=row.status==='pending_approval'&&row.actor_id===null&&state.profile?.role==='admin'?`<button class="btn-secondary text-xs" onclick="reconfirmLegacyTransactionDateAdjustment('${row.audit_log_id}')">Konfirmasi sebagai Admin</button>`:row.status==='pending_approval'&&state.profile?.role==='finance'?`<button class="btn-secondary text-xs" onclick="openTransactionDateAdjustment('${row.audit_log_id}')">Setujui</button><button class="btn-secondary text-xs mt-1" onclick="rejectTransactionDateAdjustment('${row.audit_log_id}')">Tolak</button>`:row.status==='approved'&&state.profile?.role==='finance'&&row.approved_by!==state.profile?.id?`<button class="btn-secondary text-xs" onclick="openTransactionDateAdjustment('${row.audit_log_id}')">Posting (Finance berbeda)</button>`:row.status==='pending_approval'?(row.actor_id===null?'Menunggu konfirmasi Admin':'Menunggu Finance'):row.status==='approved'?'Menunggu Finance berbeda pengguna':row.status==='posted'?'Sudah diterapkan ke basis as-adjusted':'-';const statusText=row.status==='posted'?`As-adjusted ${fmtDate(audit?.new_transaction_date)}<small class="block text-slate-500">Diproses ${fmtDate(row.adjustment_date)} oleh Finance ${escapeHtml(row.posted_by||'-')}</small>`:row.status==='approved'?`Disetujui ${escapeHtml(row.approved_by||'-')}<small class="block text-slate-500">${escapeHtml(row.approved_at||'')} · ${fmtDate(row.adjustment_date)}</small>`:row.status==='rejected'?`Ditolak ${escapeHtml(row.rejected_by||'-')}<small class="block text-slate-500">${escapeHtml(row.rejection_reason||'')}</small>`:row.status==='legacy_posted'?'Posting versi lama; perlu rekonsiliasi':'Menunggu persetujuan Finance';return `<tr><td>${escapeHtml(row.source_type)} · ${escapeHtml(row.source_id)}</td><td>${fmtDate(audit?.new_transaction_date)}${audit?.new_is_estimated?'<span class="badge badge-amber ml-2">Estimasi Owner</span>':''}</td><td>${fmtDate(audit?.old_accounting_date)}</td><td>${fmtDate(row.adjustment_date)}</td><td>${statusText}<small class="block text-slate-500">${escapeHtml(row.reason)}</small>${row.posting_reason?`<small class="block text-slate-500">Finance: ${escapeHtml(row.posting_reason)}</small>`:''}</td><td>${action}</td></tr>`}).join('')}</tbody></table></div></div>`
      :'';
  const {start:receiptStart,end:receiptEnd}=dashboardRange();
  const isReceiptInPeriod=date=>Boolean(date&&receiptStart&&receiptEnd&&receiptStart<=receiptEnd&&date>=receiptStart&&date<=receiptEnd);
  const undatedEarnedRevenue=state.revenue.filter(row=>
    row.revenue_type==='earned_revenue'&&!rentalRecognitionDate(row)
  ).length;
  const recognitionDateMismatches=state.revenue.filter(row=>{
    if(row.revenue_type!=='earned_revenue')return false;
    const serviceEnd=state.orders.find(order=>order.id===row.order_id)?.end_date;
    return Boolean(serviceEnd&&row.recognition_date&&serviceEnd!==row.recognition_date);
  }).length;
  const undatedRevenueNotice=[
    undatedEarnedRevenue
      ?`${undatedEarnedRevenue} earned revenue record tidak memiliki tanggal pengakuan maupun tanggal akhir rental dan dikecualikan dari filter periode. Tanggal input tidak digunakan sebagai pengganti.`
      :'',
    recognitionDateMismatches
      ?`${recognitionDateMismatches} earned revenue record memiliki recognition_date yang berbeda dari tanggal akhir rental. Revenue Ledger memakai tanggal akhir rental; data sumber perlu direkonsiliasi melalui migration/audit, bukan diperbarui diam-diam.`
      :''
  ].filter(Boolean).map(message=>`<div class="report-note mb-4">${message}</div>`).join('');
  const revenueRows=state.revenue.filter(row=>{
    const isDeposit=isRentalDepositRecord(row);
    const date=row.revenue_type==='earned_revenue'
      ?rentalRecognitionDate(row)
      :isDeposit
        ?effectiveTransactionDate('deposit',row.id,row.transaction_date,state.reportBasis==='adjusted')
        :row.transaction_date;
    return isReceiptInPeriod(date);
  }).map(row=>{
    const order=state.orders.find(item=>item.id===row.order_id),isEarned=row.revenue_type==='earned_revenue';
    const completionEntry=state.journalEntries.find(entry=>['rental_completion','rental_completion_adjustment'].includes(entry.source_type)&&entry.source_id===row.order_id);
    const recognitionDate=rentalRecognitionDate(row);
    const recognitionMismatch=Boolean(isEarned&&order?.end_date&&row.recognition_date&&order.end_date!==row.recognition_date);
    const displayDate=isEarned?recognitionDate:effectiveTransactionDate('deposit',row.id,row.transaction_date,state.reportBasis==='adjusted'),completionPosted=Boolean(completionEntry);
    const notes=String(row.notes||'').trim().toLowerCase();
    const editableType=row.revenue_type==='overdue_penalty'?'penalty':['dp / booking deposit','booking deposit','uang muka sewa diterima','dp booking'].includes(notes)?'deposit':null;
    const displaySource=isEarned?`<span class="block text-xs text-slate-500">${recognitionDate?`Jasa sampai ${fmtDate(recognitionDate)}`:'Tanggal pengakuan belum direkonsiliasi'}${recognitionMismatch?` · recognition_date tersimpan ${fmtDate(row.recognition_date)} (berbeda)`:''}${completionEntry&&completionEntry.entry_date!==recognitionDate?` · Jurnal posting ${fmtDate(completionEntry.entry_date)}`:''}</span>`:'';
    const estimateLabel=row.transaction_date_is_estimated?`<span class="badge badge-amber ml-2">Estimasi Owner</span><span class="block text-xs text-slate-500">${escapeHtml(row.transaction_date_estimate_reason||'Alasan estimasi belum tercatat')}</span>`:'';
    const recognitionAction=row.revenue_type==='unearned_revenue'
      ?order?.order_status==='cancelled'?'<span class="text-xs text-amber-400">Uang muka ditahan sebagai liabilitas</span>':order?.order_status!=='completed'?'<span class="text-xs text-slate-500">Menunggu rental selesai</span>':completionPosted?`<button class="btn-secondary text-xs" onclick="recognizeRevenue('${row.id}')">Jadikan Earned</button>`:'<span class="text-xs text-amber-400">Perlu rekonsiliasi jurnal</span>'
      :'';
    const editAction=editableType?transactionDateButton(editableType,row.id):'';
    return `<tr><td>${displayDate?fmtDate(displayDate):'<span class="text-amber-600">Perlu rekonsiliasi</span>'}${estimateLabel}${displaySource}${isEarned&&row.transaction_date?`<span class="block text-xs text-slate-500">Tanggal transaksi sumber: ${fmtDate(row.transaction_date)}</span>`:''}</td><td>${escapeHtml(order?.order_number||'-')}</td><td>${badge(row.revenue_type)}</td><td class="font-bold">${money(row.amount_recognized)}</td><td>${escapeHtml(row.notes||'')}</td><td>${row.created_at?escapeHtml(String(row.created_at).slice(0,19).replace('T',' ')):'-'}</td><td><div class="flex flex-wrap gap-2">${recognitionAction}${editAction}</div></td></tr>`;
  }).join('')||'<tr><td colspan="7" class="empty">Belum ada revenue record.</td></tr>';
  const receiptRows=[
    ...state.revenue.filter(record=>isRentalDepositRecord(record)&&isReceiptInPeriod(effectiveTransactionDate('deposit',record.id,record.transaction_date,state.reportBasis==='adjusted'))).map(record=>{
      const order=state.orders.find(item=>item.id===record.order_id),fullUpfront=Number(order?.total_amount)>0&&Number(order?.deposit_amount)>=Number(order?.total_amount);
      return {date:effectiveTransactionDate('deposit',record.id,record.transaction_date,state.reportBasis==='adjusted'),order,type:fullUpfront?'Lunas di Awal':'DP',method:'-',amount:record.amount_recognized,reference:'-',notes:record.notes||'-',isTest:record.is_test,isEstimated:record.transaction_date_is_estimated,estimateReason:record.transaction_date_estimate_reason,sourceType:'deposit',sourceId:record.id,createdAt:record.created_at};
    }),
    ...state.rentalPayments.filter(payment=>isReceiptInPeriod(effectiveTransactionDate('settlement',payment.id,payment.paid_at,state.reportBasis==='adjusted'))).map(payment=>{
      const order=state.orders.find(item=>item.id===payment.order_id);
      return {date:effectiveTransactionDate('settlement',payment.id,payment.paid_at,state.reportBasis==='adjusted'),order,type:'Pelunasan',method:paymentMethodLabel(payment.payment_method),amount:payment.amount,reference:payment.reference||'-',notes:payment.notes||'-',isTest:payment.is_test,isEstimated:payment.paid_at_is_estimated,estimateReason:payment.paid_at_estimate_reason,sourceType:'settlement',sourceId:payment.id,createdAt:payment.created_at};
    })
  ].sort((a,b)=>b.date.localeCompare(a.date));
  const receiptTotal=receiptRows.filter(receipt=>!receipt.isTest).reduce((sum,receipt)=>sum+Number(receipt.amount||0),0);
  const testPaymentTotal=receiptRows.filter(receipt=>receipt.isTest).reduce((sum,receipt)=>sum+Number(receipt.amount||0),0);
  const paymentRows=`${state.paymentError?'<tr><td colspan="8" class="empty">Data pelunasan belum dapat diverifikasi. Riwayat DP yang tersedia tetap ditampilkan.</td></tr>':''}${receiptRows.map(receipt=>`<tr><td>${fmtDate(receipt.date)}${receipt.isEstimated?`<span class="badge badge-amber ml-2">Estimasi Owner</span><span class="block text-xs text-slate-500">${escapeHtml(receipt.estimateReason||'')}</span>`:''}</td><td>${escapeHtml(receipt.order?.order_number||'-')} · ${escapeHtml(receipt.order?.customer_name||'-')}</td><td>${receipt.type}${receipt.isTest?'<span class="badge badge-amber ml-2">Percobaan</span>':''}</td><td>${receipt.method}</td><td class="font-bold">${money(receipt.amount)}</td><td>${escapeHtml(receipt.reference)}</td><td>${escapeHtml(receipt.notes)} ${transactionDateButton(receipt.sourceType,receipt.sourceId)}</td><td>${receipt.createdAt?escapeHtml(String(receipt.createdAt).slice(0,19).replace('T',' ')):'-'}</td></tr>`).join('')||(!state.paymentError?'<tr><td colspan="8" class="empty">Tidak ada penerimaan rental pada periode ini.</td></tr>':'')}`;
  let refundRows='<tr><td colspan="6" class="empty">Tidak ada refund pada periode ini.</td></tr>';
  if(state.refundError)refundRows='<tr><td colspan="6" class="empty">Data refund belum tersedia.</td></tr>';
  else{
    const visibleRefunds=[];
    [...state.rentalRefunds].sort((a,b)=>String(effectiveTransactionDate('refund',b.id,b.refunded_at,state.reportBasis==='adjusted')).localeCompare(String(effectiveTransactionDate('refund',a.id,a.refunded_at,state.reportBasis==='adjusted')))).forEach(refund=>{
      const date=effectiveTransactionDate('refund',refund.id,refund.refunded_at,state.reportBasis==='adjusted');
      if(!isReceiptInPeriod(date))return;
      const order=state.orders.find(item=>item.id===refund.order_id);
      const estimate=refund.refunded_at_is_estimated
        ?'<span class="badge badge-amber ml-2">Estimasi Owner</span><small class="block text-slate-500">'+escapeHtml(refund.refunded_at_estimate_reason||'')+'</small>'
        :'';
      visibleRefunds.push('<tr><td>'+fmtDate(date)+estimate+'</td><td>'+escapeHtml(order?.order_number||'-')+' · '+escapeHtml(order?.customer_name||'')+'</td><td>'+paymentMethodLabel(refund.payment_method)+'</td><td class="font-bold">'+money(refund.amount)+'</td><td>'+escapeHtml(refund.reference||'-')+' '+transactionDateButton('refund',refund.id)+'</td><td>'+escapeHtml(refund.created_at?String(refund.created_at).slice(0,19).replace('T',' '):'-')+'</td></tr>');
    });
    if(visibleRefunds.length)refundRows=visibleRefunds.join('');
  }
  const refundSection=`<div class="mt-8 mb-3"><h4 class="text-lg font-bold">Refund Uang Muka Rental</h4><p class="text-xs text-slate-500">Refund aktual mengurangi liabilitas uang muka dan Kas/Bank; sisa uang muka tidak otomatis menjadi pendapatan.</p></div><div class="table-wrap"><table class="data-table"><thead><tr><th>Tanggal refund aktual</th><th>Rental / Penyewa</th><th>Metode</th><th>Jumlah</th><th>Referensi</th><th>Tanggal pencatatan</th></tr></thead><tbody>${refundRows}</tbody></table></div>`;
  const paymentNotice=refundSection;
  const dateAuditSection=state.transactionDateAuditError
    ?'<div class="report-note mt-5">Audit tanggal transaksi belum tersedia. Label estimasi tidak dapat diverifikasi.</div>'
    :state.transactionDateAudit.length
      ?`<div class="panel p-5 mt-5"><h4 class="font-bold">Audit Tanggal Transaksi</h4><div class="table-wrap mt-3"><table class="data-table"><thead><tr><th>Waktu / order</th><th>Sumber</th><th>Tanggal transaksi lama → baru</th><th>Pengakuan lama → baru</th><th>Posting lama → baru</th><th>Estimasi</th><th>Alasan</th><th>Aktor</th></tr></thead><tbody>${[...state.transactionDateAudit].sort((a,b)=>String(b.created_at).localeCompare(String(a.created_at))).map(row=>`<tr><td>${escapeHtml(row.created_at||'-')}<br>${escapeHtml(row.order_number||'-')}</td><td>${escapeHtml(row.source_type)}</td><td>${fmtDate(row.old_transaction_date)} → ${fmtDate(row.new_transaction_date)}</td><td>${fmtDate(row.old_recognition_date)} → ${fmtDate(row.new_recognition_date)}</td><td>${fmtDate(row.old_accounting_date)} → ${fmtDate(row.new_accounting_date)}</td><td>${row.new_is_estimated?'<span class="badge badge-amber">Estimasi Owner</span>':'Tanggal ditetapkan'}</td><td>${escapeHtml(row.reason)}</td><td>${escapeHtml(row.actor_id||'-')}</td></tr>`).join('')}</tbody></table></div></div>`
      :state.profile?.role==='admin'&&state.transactionDatePolicyError
        ?'<div class="report-note mt-5">Koreksi tanggal historis belum diaktifkan karena migration kebijakan tanggal umum belum tersedia. Audit tanggal tetap ditampilkan bila datanya dapat dibaca.</div>'
        :'';
  const revenuePresetOptions=[['7days','7 hari terakhir'],['30days','30 hari terakhir'],['month','Bulan ini'],['3months','3 bulan'],['6months','6 bulan'],['12months','12 bulan'],['year','Tahun ini'],['custom','Rentang khusus']];
  const revenuePresetMarkup=revenuePresetOptions.map(([value,label])=>'<option value="'+value+'" '+(state.dashboardPreset===value?'selected':'')+'>'+label+'</option>').join('');
  const revenueCustomMarkup=state.dashboardPreset==='custom'
    ?'<div class="dashboard-custom-range"><div><label for="revenueStart">Dari tanggal</label><input id="revenueStart" type="date" class="input" value="'+receiptStart+'"></div><div><label for="revenueEnd">Sampai tanggal</label><input id="revenueEnd" type="date" class="input" value="'+receiptEnd+'"></div><button class="btn-primary" onclick="applyRevenueRange()">Terapkan</button></div>'
    :state.dashboardPreset==='year'
      ?'<div class="dashboard-custom-range"><div><label for="revenueYear">Tahun</label><input id="revenueYear" type="number" min="2000" max="2100" class="input" value="'+(state.dashboardYear||new Date().getFullYear())+'" onchange="state.dashboardYear=this.value;renderDashboard();renderRevenue()"></div></div>'
      :'<span class="text-xs text-slate-500">'+fmtDate(receiptStart)+' — '+fmtDate(receiptEnd)+'</span>';
  const revenueFilterMarkup='<div class="dashboard-filter panel mb-5"><div><label for="revenuePreset">Periode Revenue Ledger</label><select id="revenuePreset" class="input" onchange="dashboardRangeChanged(this.value)">'+revenuePresetMarkup+'</select></div>'+revenueCustomMarkup+'</div>';
  $('#page-revenue').innerHTML=`<div class="flex flex-wrap justify-between items-center gap-3 mb-5"><div><h3 class="text-xl font-bold">Revenue Ledger</h3><p class="text-xs text-slate-500">DP tetap unearned sampai rental selesai. Penerimaan pelunasan dicatat terpisah sebagai pengurang piutang.</p></div><div class="flex flex-wrap gap-2">${paymentAction}</div></div>${revenueFilterMarkup}${undatedRevenueNotice}${adjustmentSection}${dateAdjustmentSection}${transactionDateAdjustmentSection}${dateAuditSection}${paymentNotice}<div class="table-wrap"><table class="data-table"><thead><tr><th>Tanggal pengakuan / sumber</th><th>Order</th><th>Jenis</th><th>Amount</th><th>Notes</th><th>Tanggal pencatatan</th><th>Aksi</th></tr></thead><tbody>${revenueRows}</tbody></table></div><div class="mt-8 mb-3"><h4 class="text-lg font-bold">Pembayaran Rental</h4><p class="text-xs text-slate-500">DP dan pelunasan ditampilkan berdasarkan tanggal penerimaan · periode ${fmtDate(receiptStart)} — ${fmtDate(receiptEnd)}. DP ditautkan ke jurnal penerimaan asli; metode dan referensi yang tidak tersedia ditampilkan sebagai “-”. Tanggal estimasi diberi penanda.</p></div><div class="table-wrap"><table class="data-table"><thead><tr><th>Tanggal penerimaan aktual</th><th>Rental / Penyewa</th><th>Jenis Pembayaran</th><th>Metode</th><th>Jumlah</th><th>Referensi</th><th>Catatan</th><th>Tanggal pencatatan</th></tr></thead><tbody>${paymentRows}</tbody><tfoot><tr><th colspan="4" class="text-right">${state.paymentError?'Subtotal data terverifikasi':'Total penerimaan aktual periode ini'}</th><th>${money(receiptTotal)}</th><th colspan="3">${testPaymentTotal?`Pembayaran percobaan tidak termasuk total: ${money(testPaymentTotal)}`:'DP + pelunasan'}</th></tr></tfoot></table></div>`;
}
function openRentalRecognitionAdjustment(queueId){
  if(state.profile?.role!=='admin'||state.financialError||state.recognitionAdjustmentError){toast('Permintaan koreksi rental periode tertutup hanya dapat diajukan Admin setelah data diverifikasi');return}
  const adjustment=state.recognitionAdjustments.find(row=>row.id===queueId&&row.status==='pending');
  if(!adjustment){toast('Koreksi periode tidak ditemukan atau sudah diproses');return}
  openModal('Ajukan Koreksi Pendapatan Rental',`<form id="rentalRecognitionAdjustmentForm" class="space-y-4"><div class="report-note">Order ${escapeHtml(adjustment.order_number)} · jasa sampai ${fmtDate(adjustment.service_end_date)} · ${money(adjustment.total_amount)}. Permintaan akan masuk ke alur persetujuan Finance dan posting oleh Finance berbeda pengguna. Jurnal periode tertutup tidak diubah.</div><div><label>Alasan pengajuan Admin</label><textarea id="rentalAdjustmentReason" class="input" maxlength="500" required></textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn-primary">Ajukan Koreksi</button></div></form>`);
  $('#rentalRecognitionAdjustmentForm').onsubmit=async event=>{
    event.preventDefault();
    const form=event.currentTarget,button=form.querySelector('button[type="submit"]');
    button.disabled=true;
    try{
      await requestRentalCompletionPeriodAdjustment(adjustment.order_id,$('#rentalAdjustmentReason').value.trim());
      closeModal();await load();toast('Permintaan Admin tercatat; menunggu persetujuan Finance');
    }catch(error){toast(error.message||'Permintaan koreksi periode gagal')}
    finally{if(button.isConnected)button.disabled=false}
  };
}
function openAccountingPeriodAction(action){
  if(state.profile?.role!=='admin'||!sb){toast('Pengelolaan periode hanya tersedia untuk Admin di Supabase');return}
  if(state.accountingPeriodError||state.accountingPeriodAuditError){toast('Status periode atau auditnya belum dapat diverifikasi');return}
  const start=state.reportType==='balance'
    ?($('#reportEnd')?.value||state.reportEnd)
    :($('#reportStart')?.value||state.reportStart);
  const periodStart=start?`${start.slice(0,7)}-01`:'';
  const period=state.accountingPeriods.find(row=>row.period_start===periodStart);
  if(!period||typeof period.is_published!=='boolean'){toast('Migration periode transaksi belum tersedia; aksi periode dinonaktifkan');return}
  if(period.is_published){toast('Periode yang telah diterbitkan tidak dapat dibuka kembali');return}
  if(action==='close'&&!period.is_open){toast('Periode ini sudah ditutup');return}
  const publish=action==='publish';
  openModal(publish?'Terbitkan Laporan Periode':'Tutup Periode Akuntansi',`<form id="accountingPeriodActionForm" class="space-y-4"><div class="report-note">Periode ${fmtDate(period.period_start)} — ${fmtDate(period.period_end)}. ${publish?'Publikasi akan mengunci periode dan menolak posting langsung ke tanggal tersebut.':'Penutupan akan mengalihkan transaksi terlambat ke koreksi periode terbuka dengan audit.'}</div><div><label>Alasan / referensi laporan</label><textarea id="accountingPeriodReason" class="input" maxlength="500" required></textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn-primary">${publish?'Terbitkan & Kunci':'Tutup Periode'}</button></div></form>`);
  $('#accountingPeriodActionForm').onsubmit=async event=>{
    event.preventDefault();
    const form=event.currentTarget,button=form.querySelector('button[type="submit"]'),reason=$('#accountingPeriodReason').value.trim();
    button.disabled=true;
    try{
      if(!reason)throw new Error('Alasan wajib diisi');
      if(publish)await publishAccountingPeriod(periodStart,reason);
      else await setAccountingPeriodOpen(periodStart,false,reason);
      closeModal();await load();toast(publish?'Periode diterbitkan, dikunci, dan diaudit':'Periode ditutup dan diaudit');
    }catch(error){toast(error.message||'Perubahan periode gagal')}
    finally{if(button.isConnected)button.disabled=false}
  };
}
function paymentMethodLabel(method){return ({cash:'Tunai',bank_transfer:'Transfer Bank',qris:'QRIS',other:'Lainnya'})[method]||escapeHtml(method||'-')}
function rentalOutstanding(order){
  const entry=state.journalEntries.find(item=>['rental_completion','rental_completion_adjustment'].includes(item.source_type)&&item.source_id===order.id),receivable=state.accounts.find(account=>account.account_code==='1201');
  if(!entry||!receivable)return 0;
  const original=state.journalLines.filter(line=>line.journal_entry_id===entry.id&&line.account_id===receivable.id).reduce((sum,line)=>sum+Number(line.debit)-Number(line.credit),0);
  const paid=state.rentalPayments.filter(payment=>payment.order_id===order.id&&!payment.is_test).reduce((sum,payment)=>sum+Number(payment.amount),0);
  return Math.max(0,original-paid);
}
function rentalPaymentForm(){
  if(!canViewRevenue()||state.financialError){toast('Pembayaran hanya dapat dicatat Admin atau Finance setelah data finansial tersedia');return}
  if(state.paymentError){toast('Fitur pembayaran belum aktif. Terapkan migration rental_payments di Supabase terlebih dahulu.');return}
  const eligible=state.orders.filter(order=>order.order_status==='completed'&&rentalOutstanding(order)>0);
  if(!eligible.length){toast('Tidak ada piutang dari rental selesai yang perlu dibayar');return}
  openModal('Catat Pembayaran Rental',`<form id="rentalPaymentForm" class="space-y-4"><div><label>Rental</label><select id="paymentOrder" class="input" required>${eligible.map(order=>`<option value="${escapeHtml(order.id)}">${escapeHtml(order.order_number)} · ${escapeHtml(order.customer_name)} · sisa ${money(rentalOutstanding(order))}</option>`).join('')}</select></div><div><label>Jumlah pembayaran</label><input id="paymentAmount" type="number" min="0.01" step="0.01" class="input" required><p id="paymentLimit" class="text-xs text-slate-500 mt-1"></p></div><div class="grid md:grid-cols-2 gap-4"><div><label>Tanggal penerimaan kas/bank</label><input id="paymentDate" type="date" class="input" max="${today()}" value="${today()}" required><p class="text-xs text-slate-500 mt-1">Masukkan tanggal kas benar-benar diterima. Sistem tidak mengisi tanggal rental atau tanggal input sebagai pengganti.</p>${state.profile?.role==='admin'&&(!sb||!state.transactionDateAuditError)?'<label class="flex items-center gap-2 mt-2"><input id="paymentEstimated" type="checkbox">Tanggal ditetapkan sebagai estimasi Owner</label><textarea id="paymentEstimateReason" class="input mt-2" maxlength="500" placeholder="Alasan / dasar estimasi (wajib bila dicentang)" hidden></textarea>':state.profile?.role==='admin'?'<p class="text-xs text-amber-600 mt-2">Penandaan estimasi menunggu migration audit tanggal transaksi.</p>':''}</div><div><label>Metode</label><select id="paymentMethod" class="input"><option value="bank_transfer">Transfer Bank</option><option value="cash">Tunai</option><option value="qris">QRIS</option><option value="other">Lainnya</option></select></div></div><div><label>Referensi / nomor bukti</label><input id="paymentReference" class="input" maxlength="120"></div><div><label>Catatan</label><textarea id="paymentNotes" class="input" maxlength="500" rows="2"></textarea></div><div class="flex justify-end gap-2"><button type="button" class="btn-secondary" onclick="closeModal()">Batal</button><button type="submit" class="btn-primary">Simpan Pembayaran</button></div></form>`);
  const updateLimit=()=>{const order=eligible.find(item=>item.id===$('#paymentOrder').value),remaining=order?rentalOutstanding(order):0,date=$('#paymentDate');$('#paymentAmount').max=remaining.toFixed(2);$('#paymentAmount').value=remaining.toFixed(2);$('#paymentLimit').textContent=`Maksimal sisa piutang: ${money(remaining)}`;date.removeAttribute('min');date.max=today()};
  $('#paymentOrder').onchange=updateLimit;
  const paymentEstimated=$('#paymentEstimated'),paymentEstimateReason=$('#paymentEstimateReason');
  if(paymentEstimated&&paymentEstimateReason)paymentEstimated.addEventListener('change',()=>{paymentEstimateReason.hidden=!paymentEstimated.checked;paymentEstimateReason.required=paymentEstimated.checked});
  updateLimit();
  $('#rentalPaymentForm').dataset.idempotencyKey=uid();
  $('#rentalPaymentForm').onsubmit=async event=>{
    event.preventDefault();
    const form=event.currentTarget,button=form.querySelector('button[type="submit"]');
    button.disabled=true;
    try{
      const paymentEstimated=$('#paymentEstimated')?.checked===true,paymentEstimateReason=$('#paymentEstimateReason')?.value.trim()||'';
      if(paymentEstimated&&!paymentEstimateReason)throw new Error('Alasan estimasi tanggal pelunasan wajib diisi');
      await recordRentalPayment({order_id:$('#paymentOrder').value,amount:Number($('#paymentAmount').value),paid_at:$('#paymentDate').value,payment_method:$('#paymentMethod').value,reference:$('#paymentReference').value.trim(),notes:$('#paymentNotes').value.trim()},form.dataset.idempotencyKey,{paymentEstimated,paymentReason:paymentEstimateReason});
      closeModal();await load();toast('Pembayaran tersimpan; kas, piutang, dashboard, dan laporan diperbarui');
    }catch(error){toast(error.message||'Gagal mencatat pembayaran')}
    finally{if(button.isConnected)button.disabled=false}
  };
}
async function recognizeRevenue(id){
  if(!canViewRevenue()){toast('Akses Revenue Ledger hanya untuk Admin dan Finance');return}
  const revenue=state.revenue.find(x=>x.id===id),order=revenue&&state.orders.find(x=>x.id===revenue.order_id);
  if(!revenue||revenue.revenue_type!=='unearned_revenue'){toast('Unearned revenue tidak ditemukan atau sudah diakui');return}
  if(order?.order_status!=='completed'){toast('Rental harus selesai sebelum pendapatan dapat diakui');return}
  if(!state.journalEntries.some(entry=>['rental_completion','rental_completion_adjustment'].includes(entry.source_type)&&entry.source_id===order.id)){toast('Pendapatan historis perlu direkonsiliasi sebelum diakui');return}
  try{await recognizeUnearnedRevenue(id);await load();toast('Revenue berhasil diakui sebagai earned')}catch(error){toast(error.message||'Gagal mengakui revenue')}
}
function journalRows(adjusted=true){
  const accountMap=new Map(state.accounts.map(account=>[account.id,account]));
  const corrections=new Map();
  if(adjusted&&!state.dateAdjustmentError&&!state.transactionDateAdjustmentError){
    for(const adjustment of state.dateAdjustments){
      const request=state.transactionDateAdjustments.find(queue=>
        queue.source_type===adjustment.source_type&&queue.source_id===adjustment.source_id
      );
      if(request)continue;
      const entry=state.journalEntries.find(row=>
        row.source_type===adjustment.source_type
        &&(row.source_id===adjustment.source_id||row.id===adjustment.source_id)
      );
      if(entry)corrections.set(entry.id,adjustment.transaction_date);
    }
    if(!state.transactionDateAuditError){
      const requests=state.transactionDateAdjustments
        .map(queue=>({queue,audit:state.transactionDateAudit.find(row=>row.id===queue.audit_log_id)}))
        .filter(row=>row.queue.status==='posted')
        .filter(row=>row.audit)
        .sort((a,b)=>String(a.audit.created_at||'').localeCompare(String(b.audit.created_at||'')));
      for(const {queue,audit} of requests){
        if(audit.new_transaction_date)
          corrections.set(queue.original_journal_entry_id,audit.new_transaction_date);
      }
    }
    for(const queue of (state.recognitionAdjustments||[]).filter(row=>
      row.status==='posted'&&row.journal_entry_id&&row.service_end_date
    )){
      corrections.set(queue.journal_entry_id,queue.service_end_date);
    }
  }
  const entries=new Map(state.journalEntries.map(entry=>{
    const effectiveDate=corrections.get(entry.id);
    return [entry.id,effectiveDate
      ?{...entry,entry_date:effectiveDate,original_entry_date:entry.entry_date,adjusted_from_correction:true}
      :entry];
  }));
  return state.journalLines
    .map(line=>({line,account:accountMap.get(line.account_id),entry:entries.get(line.journal_entry_id)}))
    .filter(row=>row.account&&row.entry);
}
function accountNet(lines,account){return lines.filter(x=>x.account.id===account.id).reduce((sum,x)=>sum+(account.normal_balance==='debit'?Number(x.line.debit)-Number(x.line.credit):Number(x.line.credit)-Number(x.line.debit)),0)}
function reportRows(){const start=$('#reportStart')?.value||state.reportStart,end=$('#reportEnd')?.value||state.reportEnd;return {start,end,rows:journalRows(state.reportBasis==='adjusted').filter(x=>x.entry.entry_date<=end)}}
function setReportType(type){state.reportType=type;renderReports();enhanceOperationalTables()}
function setReportBasis(basis){state.reportBasis=basis==='issued'?'issued':'adjusted';renderReports();enhanceOperationalTables()}
function renderReports(){
  if(!canViewRevenue()){return}
  if(state.financialError){
    $('#page-reports').innerHTML=`<div class="panel p-5"><h3 class="font-bold">Laporan keuangan belum dapat dimuat</h3><p class="text-sm text-slate-500 mt-2">${state.financialError.message||'RPC finansial Supabase tidak dapat dipanggil.'}</p><p class="text-sm text-amber-400 mt-3">Pastikan migration hardening dan accounting sudah diterapkan, lalu reload schema cache Supabase.</p><button class="btn-secondary mt-4" onclick="load()">Coba Lagi</button></div>`;
    return;
  }
  const adjustedUnavailable=Boolean(state.recognitionAdjustmentError||state.dateAdjustmentError||state.transactionDateAdjustmentError||state.transactionDateAuditError);
  const adjustedFallback=state.reportBasis==='adjusted'&&adjustedUnavailable;
  if(adjustedFallback)state.reportBasis='issued';
  const {start,end,rows}=reportRows(),periodRows=rows.filter(x=>x.entry.entry_date>=start&&x.entry.entry_date<=end),accounts=state.accounts;
  const totals=periodRows.reduce((acc,x)=>{acc.debit+=Number(x.line.debit);acc.credit+=Number(x.line.credit);return acc},{debit:0,credit:0});
  const isDebit=a=>a.normal_balance==='debit';
  const balanceAtEnd=a=>accountNet(rows.filter(x=>x.entry.entry_date<=end),a);
  const activity=a=>accountNet(periodRows,a);
  const incomeAccounts=accounts.filter(a=>a.account_type==='income'),expenseAccounts=accounts.filter(a=>a.account_type==='expense');
  const currentIncome=incomeAccounts.reduce((sum,a)=>sum+activity(a),0),currentExpenses=expenseAccounts.reduce((sum,a)=>sum+activity(a),0),netIncome=currentIncome-currentExpenses;
  const cumulativeIncome=incomeAccounts.reduce((sum,a)=>sum+balanceAtEnd(a),0),cumulativeExpenses=expenseAccounts.reduce((sum,a)=>sum+balanceAtEnd(a),0);
  const assets=accounts.filter(a=>a.account_type==='asset').map(account=>({account,amount:balanceAtEnd(account)}));
  const liabilities=accounts.filter(a=>a.account_type==='liability').map(account=>({account,amount:balanceAtEnd(account)}));
  const equity=accounts.filter(a=>a.account_type==='equity').map(account=>({account,amount:balanceAtEnd(account)}));
  const totalAssets=assets.reduce((sum,x)=>sum+x.amount,0),totalLiabilities=liabilities.reduce((sum,x)=>sum+x.amount,0);
  const totalEquity=equity.reduce((sum,x)=>sum+x.amount,0)+cumulativeIncome-cumulativeExpenses;
  const cashAccounts=accounts.filter(a=>a.is_cash),cashAtStart=cashAccounts.reduce((sum,a)=>sum+accountNet(rows.filter(x=>x.entry.entry_date<start),a),0);
  const cashMovement=periodRows.filter(x=>x.account.is_cash).reduce((sum,x)=>sum+Number(x.line.debit)-Number(x.line.credit),0);
  const cashAtEnd=cashAtStart+cashMovement;
  const accountTypes={asset:'Aset',liability:'Liabilitas',equity:'Ekuitas',income:'Pendapatan',expense:'Beban'};
  const typeNames={income:'Laba Rugi',balance:'Neraca',cash:'Pergerakan Kas',trial:'Neraca Saldo',journal:'Jurnal Umum'};
  const tabs=[['income','Laba Rugi'],['balance','Neraca'],['cash','Kas/Bank'],['trial','Neraca Saldo'],['journal','Jurnal']];
  const table=(headers,body)=>`<div class="table-wrap mt-4"><table class="data-table"><thead><tr>${headers.map(x=>`<th>${x}</th>`).join('')}</tr></thead><tbody>${body||`<tr><td colspan="${headers.length}" class="empty">Belum ada jurnal terposting pada periode ini.</td></tr>`}</tbody></table></div>`;
  let content='';
  if(state.reportType==='income'){
    const body=[`<tr><td colspan="2"><b>PENDAPATAN</b></td></tr>`,...incomeAccounts.map(a=>`<tr><td>${a.account_code} · ${a.name}</td><td class="text-right">${money(activity(a))}</td></tr>`),`<tr class="report-total"><td>Total Pendapatan</td><td class="text-right">${money(currentIncome)}</td></tr>`,`<tr><td colspan="2"><b>BEBAN</b></td></tr>`,...expenseAccounts.map(a=>`<tr><td>${a.account_code} · ${a.name}</td><td class="text-right">${money(activity(a))}</td></tr>`),`<tr class="report-total"><td>Total Beban</td><td class="text-right">${money(currentExpenses)}</td></tr>`,`<tr class="report-total"><td>Laba (Rugi) Bersih</td><td class="text-right">${money(netIncome)}</td></tr>`].join('');
    content=table(['Akun','Jumlah'],body);
  }else if(state.reportType==='balance'){
    const body=[
      `<tr><td colspan="2"><b>ASET</b></td></tr>`,...assets.map(x=>`<tr><td>${x.account.account_code} · ${x.account.name}</td><td class="text-right">${money(x.amount)}</td></tr>`),`<tr class="report-total"><td>Total Aset</td><td class="text-right">${money(totalAssets)}</td></tr>`,
      `<tr><td colspan="2"><b>LIABILITAS</b></td></tr>`,...liabilities.map(x=>`<tr><td>${x.account.account_code} · ${x.account.name}</td><td class="text-right">${money(x.amount)}</td></tr>`),`<tr class="report-total"><td>Total Liabilitas</td><td class="text-right">${money(totalLiabilities)}</td></tr>`,
      `<tr><td colspan="2"><b>EKUITAS</b></td></tr>`,...equity.map(x=>`<tr><td>${x.account.account_code} · ${x.account.name}</td><td class="text-right">${money(x.amount)}</td></tr>`),`<tr><td>Saldo laba berjalan</td><td class="text-right">${money(cumulativeIncome-cumulativeExpenses)}</td></tr>`,`<tr class="report-total"><td>Total Liabilitas & Ekuitas</td><td class="text-right">${money(totalLiabilities+totalEquity)}</td></tr>`,`<tr><td>Status keseimbangan</td><td class="text-right">${Math.abs(totalAssets-totalLiabilities-totalEquity)<0.01?'Seimbang':'Belum seimbang'}</td></tr>`
    ].join('');
    content=table(['Posisi per '+fmtDate(end),'Jumlah'],body);
  }else if(state.reportType==='cash'){
    const cashBody=`<tr><td>Saldo awal kas & bank</td><td class="text-right">${money(cashAtStart)}</td></tr><tr><td>Perubahan bersih dari jurnal dalam periode</td><td class="text-right">${money(cashMovement)}</td></tr><tr class="report-total"><td>Saldo akhir kas & bank</td><td class="text-right">${money(cashAtEnd)}</td></tr>`;
    const actualCash=rentalCashTransactions(state.reportBasis==='adjusted').filter(row=>row.date>=start&&row.date<=end);
    const actualReceipts=actualCash.filter(row=>row.type!=='Refund'&&!row.isTest).reduce((sum,row)=>sum+row.amount,0);
    const actualRefunds=actualCash.filter(row=>row.type==='Refund').reduce((sum,row)=>sum+row.amount,0);
    const actualCashBody=actualCash.map(row=>{
      const order=state.orders.find(item=>item.id===row.orderId);
      return `<tr><td>${fmtDate(row.date)}</td><td>${escapeHtml(order?.order_number||'-')}</td><td>${row.type}${row.isEstimated?'<span class="badge badge-amber ml-2">Estimasi Owner</span>':''}${row.isTest?'<span class="badge badge-amber ml-2">Percobaan</span>':''}</td><td class="text-right">${money(row.amount)}</td></tr>`;
    }).join('')||'<tr><td colspan="4" class="empty">Tidak ada transaksi kas rental pada periode ini.</td></tr>';
    const receiptCompleteness=state.paymentError||state.refundError||state.dateAdjustmentError?'Data penerimaan atau audit tanggal belum lengkap; angka di bawah hanya subtotal transaksi yang berhasil diverifikasi.':'Tanggal DP, pelunasan, dan refund berasal dari tanggal kas aktual.';
    content=`<div class="report-note mt-4">Saldo dan perubahan kas mengikuti tanggal jurnal akuntansi. Penerimaan dan refund di bawah ini mengikuti tanggal kas aktual; transaksi tanggalnya berada pada periode tutup dapat memiliki tanggal posting berbeda yang tercatat pada audit.</div>${table(['Ringkasan saldo dari jurnal','Jumlah'],cashBody)}<div class="report-note mt-4">${receiptCompleteness} Total penerimaan bruto: ${money(actualReceipts)} · Refund: ${money(actualRefunds)} · Neto aktual: ${money(actualReceipts-actualRefunds)}.</div>${table(['Tanggal aktual','Order','Jenis','Jumlah'],actualCashBody)}`;
  }else if(state.reportType==='trial'){
    const body=accounts.map(a=>{const amount=balanceAtEnd(a),debitBalance=isDebit(a)?Math.max(0,amount):Math.max(0,-amount),creditBalance=isDebit(a)?Math.max(0,-amount):Math.max(0,amount);return `<tr><td>${a.account_code}</td><td>${a.name}</td><td>${accountTypes[a.account_type]}</td><td class="text-right">${money(debitBalance)}</td><td class="text-right">${money(creditBalance)}</td></tr>`}).join('')+`<tr class="report-total"><td colspan="3">Total</td><td class="text-right">${money(accounts.reduce((s,a)=>{const v=balanceAtEnd(a);return s+(isDebit(a)?Math.max(0,v):Math.max(0,-v))},0))}</td><td class="text-right">${money(accounts.reduce((s,a)=>{const v=balanceAtEnd(a);return s+(isDebit(a)?Math.max(0,-v):Math.max(0,v))},0))}</td></tr>`;
    content=table(['Kode','Nama akun','Kelompok','Debit','Kredit'],body);
  }else{
      const grouped=[...new Map(periodRows.map(row=>[row.entry.id,row.entry])).values()].sort((a,b)=>a.entry_date.localeCompare(b.entry_date));
      const body=grouped.map(e=>{const lines=state.journalLines.filter(x=>x.journal_entry_id===e.id);return lines.map((line,index)=>{const a=accounts.find(x=>x.id===line.account_id);return `<tr><td>${fmtDate(e.entry_date)}${e.adjusted_from_correction?'<small class="block text-slate-500">Tanggal jurnal resmi '+fmtDate(e.original_entry_date)+'</small>':''}</td><td>${e.entry_number||'-'}</td><td>${index===0?e.description:''}</td><td>${a?`${a.account_code} · ${a.name}`:'-'}</td><td class="text-right">${Number(line.debit)?money(line.debit):'-'}</td><td class="text-right">${Number(line.credit)?money(line.credit):'-'}</td></tr>`}).join('')}).join('');
    content=table(['Tanggal','No. Jurnal','Keterangan','Akun','Debit','Kredit'],body);
  }
  const demoNotice=DEMO_MODE?'<div class="report-note mb-4"><b>MODE DEMO — DATA SIMULASI</b><span> Contoh jurnal lokal untuk demonstrasi. Bukan catatan Supabase atau laporan keuangan resmi.</span></div>':'<div class="report-note mb-4">Laporan dihitung dari jurnal terposting. Revenue Ledger lama yang belum diposting tidak dimasukkan; saldo historis sebelum fitur akuntansi aktif perlu rekonsiliasi.</div>';
  const emptyNotice=state.journalEntries.length===0?'<div class="report-note mb-4">Belum ada jurnal terposting. Angka laporan tidak mengambil data dari Revenue Ledger.</div>':'';
  const selectedPublishedPeriod=state.accountingPeriods.find(period=>period.period_start<=end&&period.period_end>=start&&period.is_published);
  const selectedSnapshot=selectedPublishedPeriod&&state.periodReportSnapshots.find(snapshot=>snapshot.period_start===selectedPublishedPeriod.period_start);
  const reportBasisNotice=state.reportBasis==='issued'
    ?selectedSnapshot
      ?`<div class="report-note mt-3">Basis as-issued: memakai tanggal jurnal asli; snapshot publikasi untuk audit tersimpan ${escapeHtml(selectedSnapshot.published_at||'')}.</div>`
      :selectedPublishedPeriod
        ?'<div class="report-note mt-3">Snapshot laporan periode ini tidak tersedia. Angka as-issued direkonstruksi dari jurnal asli yang masih dapat dibaca; bukan salinan snapshot saat publikasi.</div>'
        :'<div class="report-note mt-3">Basis as-issued memakai tanggal jurnal asli. Jika periode telah diterbitkan sebelum snapshot migration 2600, snapshot historis tidak dapat dibuat ulang dengan aman.</div>'
    :'<div class="report-note mt-3">Basis as-adjusted menerapkan koreksi yang diajukan Admin, disetujui Finance, dan diposting Finance berbeda pengguna. Tanggal transaksi ekonomi dan tanggal jurnal resmi tetap diaudit terpisah; koreksi tanggal murni tidak membuat jurnal GL baru.</div>';
  const adjustedFallbackNotice=adjustedFallback
    ?'<div class="report-note mb-4" role="status"><b>As-adjusted belum dapat diverifikasi.</b> Ditampilkan laporan as-issued berdasarkan tanggal jurnal resmi; koreksi ekonomis belum diterapkan. Periksa akses data audit atau migration koreksi tanggal, lalu coba muat ulang.</div>'
    :'';
  const recognitionIssueNotice=state.recognitionAdjustmentError
    ?'<div class="report-note mb-4">Antrean koreksi periode tidak dapat diverifikasi. Jangan menganggap laporan telah mencakup transaksi rental yang tertunda.</div>'
    :state.dateAdjustmentError
      ?'<div class="report-note mb-4">Audit perbedaan tanggal transaksi dan tanggal posting tidak dapat diverifikasi.</div>'
    :`${state.recognitionAdjustments.some(row=>row.status==='pending')?`<div class="report-note mb-4">${state.recognitionAdjustments.filter(row=>row.status==='pending').length} transaksi rental menunggu koreksi periode; dampak finansialnya belum masuk ke jurnal.</div>`:''}${state.transactionDateAdjustments.some(row=>['pending_approval','approved'].includes(row.status))?`<div class="report-note mb-4">${state.transactionDateAdjustments.filter(row=>['pending_approval','approved'].includes(row.status)).length} koreksi tanggal menunggu persetujuan Admin atau penerapan Finance; belum masuk ke basis as-adjusted.</div>`:''}${state.transactionDateAdjustmentError?'<div class="report-note mb-4">Antrean koreksi tanggal tidak dapat diverifikasi; periksa Revenue Ledger sebelum menggunakan laporan ini.</div>':''}${state.periodReportSnapshotError?'<div class="report-note mb-4">Snapshot as-issued tidak dapat diverifikasi.</div>':''}${legacyRentalRecognitionMismatches(state.reportBasis==='adjusted').length?`<div class="report-note mb-4">${legacyRentalRecognitionMismatches(state.reportBasis==='adjusted').length} jurnal completion berbeda dari tanggal akhir rental pada basis laporan terpilih.</div>`:''}`;
  const tabMarkup=tabs.map(([key,label])=>`<button class="report-tab ${state.reportType===key?'active':''}" onclick="setReportType('${key}')">${label}</button>`).join('');
  const reportPeriod=state.reportType==='balance'?`Posisi hingga ${fmtDate(end)}`:`Periode ${fmtDate(start)} — ${fmtDate(end)}`;
  const reportTotals=state.reportType==='trial'?accounts.reduce((acc,a)=>{const v=balanceAtEnd(a);acc.debit+=isDebit(a)?Math.max(0,v):Math.max(0,-v);acc.credit+=isDebit(a)?Math.max(0,-v):Math.max(0,v);return acc},{debit:0,credit:0}):totals;
  const periodReferenceDate=state.reportType==='balance'?end:start;
  const selectedPeriodStart=periodReferenceDate?`${periodReferenceDate.slice(0,7)}-01`:'';
  const selectedAccountingPeriod=state.accountingPeriods.find(period=>period.period_start===selectedPeriodStart);
  const periodControl=state.profile?.role==='admin'&&sb
    ?state.accountingPeriodError||state.accountingPeriodAuditError
      ?'<div class="report-note mt-4">Status periode atau log audit tidak dapat diverifikasi. Aksi tutup/publikasi dinonaktifkan.</div>'
      :selectedAccountingPeriod&&typeof selectedAccountingPeriod.is_published==='boolean'
        ?`<div class="panel p-4 mt-4 flex flex-wrap items-center justify-between gap-3"><div><b>Periode ${fmtDate(selectedAccountingPeriod.period_start)} — ${fmtDate(selectedAccountingPeriod.period_end)}</b><p class="text-xs text-slate-500">${selectedAccountingPeriod.is_published?selectedSnapshot?`Laporan diterbitkan dan dikunci; snapshot as-issued tersimpan ${escapeHtml(selectedSnapshot.published_at||'')}.`:'Laporan diterbitkan dan dikunci, tetapi snapshot as-issued belum tersedia.':'Terbuka untuk posting transaksi.'}</p></div><div class="flex gap-2">${selectedAccountingPeriod.is_open?'<button class="btn-secondary" onclick="openAccountingPeriodAction(&quot;close&quot;)">Tutup Periode</button>':''}${!selectedAccountingPeriod.is_published?'<button class="btn-primary" onclick="openAccountingPeriodAction(&quot;publish&quot;)">Terbitkan & Kunci</button>':''}</div></div>`
        :'<div class="report-note mt-4">Pengelolaan periode memerlukan migration 20261104240000_rental_transaction_period_policy.sql dan log audit yang tersedia.</div>'
    :'';
  const periodAuditSection=state.accountingPeriodAuditError
    ?'<div class="report-note mt-4">Log perubahan status periode akuntansi belum dapat dimuat.</div>'
    :state.accountingPeriodAudit.length
      ?`<div class="panel p-5 mt-5"><h4 class="font-bold">Audit Penutupan / Publikasi Periode</h4><div class="table-wrap mt-3"><table class="data-table"><thead><tr><th>Periode</th><th>Aksi</th><th>Status</th><th>Alasan</th><th>Aktor / waktu</th></tr></thead><tbody>${[...state.accountingPeriodAudit].sort((a,b)=>String(b.created_at).localeCompare(String(a.created_at))).map(row=>`<tr><td>${fmtDate(row.period_start)} — ${fmtDate(row.period_end)}</td><td>${escapeHtml(row.action)}</td><td>${row.old_is_open?'Terbuka':'Tertutup'} / ${row.new_is_open?'Terbuka':'Tertutup'} · ${row.new_is_published?'Terbit':'Belum terbit'}</td><td>${escapeHtml(row.reason)}</td><td class="font-mono text-xs">${escapeHtml(row.actor_id||'-')}<small class="block text-slate-500">${escapeHtml(row.created_at||'-')}</small></td></tr>`).join('')}</tbody></table></div></div>`
      :'';
  $('#page-reports').innerHTML=`<div class="reports-heading"><div><span class="kicker">ACCOUNTING · POSTED LEDGER</span><h3 class="text-2xl font-bold mt-2">Laporan Keuangan</h3><p class="text-sm text-slate-500 mt-1">Angka berasal dari jurnal terposting, dengan basis as-issued atau as-adjusted yang dinyatakan jelas.</p></div><span class="badge badge-green">${state.journalEntries.length} JURNAL</span></div>${demoNotice}${emptyNotice}${adjustedFallbackNotice}${recognitionIssueNotice}<div class="panel report-toolbar mt-5"><div><label for="reportStart">Dari tanggal</label><input id="reportStart" class="input" type="date" value="${start}"></div><div><label for="reportEnd">Sampai tanggal</label><input id="reportEnd" class="input" type="date" value="${end}"></div><div><label for="reportBasis">Basis laporan</label><select id="reportBasis" class="input" onchange="setReportBasis(this.value)"><option value="adjusted" ${state.reportBasis==='adjusted'?'selected':''} ${adjustedUnavailable?'disabled':''}>As-adjusted${adjustedUnavailable?' (belum tersedia)':''}</option><option value="issued" ${state.reportBasis==='issued'?'selected':''}>As-issued</option></select></div><button class="btn-primary" onclick="applyReportPeriod()">Terapkan Periode</button></div>${reportBasisNotice}${periodControl}${periodAuditSection}<div class="report-tabs mt-5">${tabMarkup}</div><div class="panel report-card mt-4"><div class="flex flex-wrap justify-between items-center gap-3"><div><h4 class="text-lg font-bold">${typeNames[state.reportType]}</h4><p class="text-xs text-slate-500">${reportPeriod}</p></div><div class="report-export-actions">${state.reportType!=='balance'?`<div class="report-total-chip">Debit ${money(reportTotals.debit)} · Kredit ${money(reportTotals.credit)}</div>`:''}<button type="button" class="btn-secondary" onclick="exportReportCsv()">Ekspor CSV</button><button type="button" class="btn-secondary" onclick="window.print()">Cetak</button></div></div>${content}</div>`;
}
function applyReportPeriod(){const start=$('#reportStart').value,end=$('#reportEnd').value;if(!start||!end||start>end){toast('Rentang tanggal laporan tidak valid');return}state.reportStart=start;state.reportEnd=end;renderReports();enhanceOperationalTables()}
function exportReportCsv(){
  const table=$('#page-reports .report-card .data-table');
  if(!table){toast('Data laporan belum tersedia untuk diekspor');return}
  const csv=[...table.rows].map(row=>[...row.cells].map(cell=>`"${cell.innerText.replace(/\s+/g,' ').trim().replace(/"/g,'""')}"`).join(',')).join('\r\n');
  const basis=state.reportBasis==='issued'?'As-issued':'As-adjusted';
  const metadata=`"Basis laporan","${basis}"\r\n"Periode","${state.reportStart} — ${state.reportEnd}"`;
  const blob=new Blob(['\ufeff',metadata,'\r\n',csv],{type:'text/csv;charset=utf-8'});
  const url=URL.createObjectURL(blob),link=document.createElement('a');
  link.href=url;link.download=`maurent-${state.reportBasis}-${state.reportType}-${state.reportStart}-${state.reportEnd}.csv`;
  document.body.appendChild(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
}
function openModal(title,body){$('#modalTitle').textContent=title;$('#modalBody').innerHTML=body;$('#modal').classList.remove('hidden')}
function closeModal(){$('#modal').classList.add('hidden')}
let authTransition=0;
async function activateAuthSession(session){
  const transition=++authTransition;
  state.session=session;
  if(!session){state.profile=null;showAuth();return}
  if(state.profile?.id===session.user.id)return;
  try{
    const profile=await getProfile(session.user);
    if(transition!==authTransition)return;
    if(!profile)throw new Error('Profil aplikasi tidak ditemukan. Minta administrator mengaktifkan akun ini.');
    state.profile=profile;showApp();
  }catch(error){
    if(transition!==authTransition)return;
    state.profile=null;showAuth();$('#authMessage').textContent=`Gagal memuat profil: ${error.message||'Kesalahan tidak diketahui'}`;
  }
}
async function boot(){
  if(!sb){
    state.session={user:{id:'demo'}};state.profile={id:'demo',full_name:'MauRent Demo',role:'admin'};showApp();return;
  }
  sb.auth.onAuthStateChange((_event,session)=>{
    window.setTimeout(()=>{void activateAuthSession(session)},0);
  });
  try{await activateAuthSession(await getSession())}
  catch(error){state.session=null;state.profile=null;showAuth();$('#authMessage').textContent=`Gagal memeriksa sesi: ${error.message||'Kesalahan tidak diketahui'}`}
}
function showApp(){$('#authScreen').classList.add('hidden');$('#appShell').classList.remove('hidden');const name=state.profile?.full_name||'User',role=state.profile?.role||'crew_technician';$('#sideUser').textContent=name;$('#sideRole').textContent=role;$('#headerUser').textContent=name;$('#headerRole').textContent=role;$('#userAvatar').textContent=name.slice(0,1).toUpperCase();$('#modeBadge').textContent=sb?'SUPABASE':'DEMO MODE';load()}
function showAuth(){$('#authScreen').classList.remove('hidden');$('#appShell').classList.add('hidden')}
function setAuthMode(mode){state.loginMode=mode;$('#loginTab').classList.toggle('active',mode==='login');$('#registerTab').classList.toggle('active',mode==='register');$('#nameWrap').classList.toggle('hidden',mode==='login');$('#roleWrap').classList.toggle('hidden',mode==='login');$('#authSubmit').textContent=mode==='login'?'Masuk':'Buat Akun'}
$('#loginTab').onclick=()=>setAuthMode('login');$('#registerTab').onclick=()=>setAuthMode('register');$('#demoLaunch').onclick=()=>{location.search='?demo=1'};$('#authForm').onsubmit=async e=>{e.preventDefault();$('#authMessage').textContent='Memproses...';try{if(state.loginMode==='login'){const session=await signIn($('#authEmail').value,$('#authPassword').value);await activateAuthSession(session)}else{await signUp($('#authName').value,$('#authRole').value,$('#authEmail').value,$('#authPassword').value);if(!sb){state.profile={id:'demo',full_name:$('#authName').value,role:$('#authRole').value};showApp()}else $('#authMessage').textContent='Registrasi berhasil. Cek email jika confirmation aktif.'}}catch(err){$('#authMessage').textContent=err.message}}
const sidebar=$('#sidebar'),navigationButton=$('#collapseBtn'),mobileNavigation=window.matchMedia('(max-width: 800px)');
function closeMobileNavigation(){
  sidebar.classList.remove('mobile-open');sidebar.inert=mobileNavigation.matches;
  $('#navBackdrop')?.classList.remove('visible');document.body.classList.remove('mobile-nav-open');
  navigationButton.setAttribute('aria-expanded','false');
}
sidebar.inert=mobileNavigation.matches;
if(mobileNavigation.matches)navigationButton.setAttribute('aria-expanded','false');
$('#logoutBtn').onclick=async()=>{try{await signOut();state.session=null;state.profile=null;showAuth()}catch(error){toast(error.message||'Logout gagal')}};
navigationButton.onclick=()=>{
  if(mobileNavigation.matches){
    const open=sidebar.classList.toggle('mobile-open');
    sidebar.inert=!open;$('#navBackdrop')?.classList.toggle('visible',open);
    document.body.classList.toggle('mobile-nav-open',open);navigationButton.setAttribute('aria-expanded',String(open));
  }else{
    const collapsed=sidebar.classList.toggle('collapsed');
    navigationButton.setAttribute('aria-expanded',String(!collapsed));
  }
};
$('#navBackdrop')?.addEventListener('click',closeMobileNavigation);
mobileNavigation.addEventListener('change',event=>{
  if(event.matches){sidebar.classList.remove('collapsed');closeMobileNavigation()}
  else{sidebar.classList.remove('mobile-open');sidebar.inert=false;$('#navBackdrop')?.classList.remove('visible');document.body.classList.remove('mobile-nav-open');navigationButton.setAttribute('aria-expanded',String(!sidebar.classList.contains('collapsed')))}
});
$('#modalClose').onclick=closeModal;
$('#modal').onclick=e=>{if(e.target.id==='modal')closeModal()};
$('#refreshBtn').onclick=load;
$$('.nav-item').forEach(x=>x.onclick=()=>{go(x.dataset.page);closeMobileNavigation()});
boot();
