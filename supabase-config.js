// MauRent Supabase v2 CDN client + data access layer
const MAURENT_CONFIG = {
  url: localStorage.getItem('maurent_supabase_url') || 'https://mytahbgrhklhoyygijgg.supabase.co',
  anonKey: localStorage.getItem('maurent_supabase_anon') || 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im15dGFoYmdyaGtsaG95eWdpamdnIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODk5OTYyNzQsImV4cCI6MjEwNTU3MjI3NH0._8ppUEOnQC3xmg7OeOIcwvUnk78j1EOWOthSz0VLKek'
};
let sb = null;
if (window.supabase && MAURENT_CONFIG.url && MAURENT_CONFIG.anonKey) sb = window.supabase.createClient(MAURENT_CONFIG.url, MAURENT_CONFIG.anonKey);

const DemoDB = {
  key:'maurent_demo_v2',
  load(){return JSON.parse(localStorage.getItem(this.key)||'null')||this.seed()},
  save(db){localStorage.setItem(this.key,JSON.stringify(db));return db},
  seed(){const db={profiles:[{id:'demo',full_name:'MauRent Admin',role:'admin'}],items:[
    {id:'i1',item_code:'AUD-001',name:'Line Array Sound System',category:'Sound System',total_stock:8,rented_stock:3,maintenance_stock:0,rental_rate_per_day:250000,status:'ready'},
    {id:'i2',item_code:'MIC-001',name:'Wireless Microphone',category:'Microphone',total_stock:20,rented_stock:6,maintenance_stock:2,rental_rate_per_day:75000,status:'ready'},
    {id:'i3',item_code:'LGT-001',name:'Moving Head Beam',category:'Lighting',total_stock:12,rented_stock:4,maintenance_stock:0,rental_rate_per_day:150000,status:'ready'},
    {id:'i4',item_code:'LED-001',name:'LED Screen P2.9',category:'Stage & Rigging',total_stock:6,rented_stock:2,maintenance_stock:0,rental_rate_per_day:900000,status:'ready'},
    {id:'i5',item_code:'GEN-001',name:'Genset 100 KVA',category:'Genset/Power',total_stock:3,rented_stock:1,maintenance_stock:1,rental_rate_per_day:850000,status:'ready'}],
    orders:[{id:'o1',order_number:'MR-2026-001',customer_name:'PT Event Nusantara',event_name:'Corporate Summit',start_date:'2026-09-27',end_date:'2026-09-29',total_days:3,total_amount:6150000,deposit_amount:3000000,payment_status:'dp_unearned',order_status:'active_rent',created_at:new Date().toISOString()}],
    orderItems:[{id:'oi1',order_id:'o1',item_id:'i1',qty:3,price_per_day:250000,subtotal:2250000},{id:'oi2',order_id:'o1',item_id:'i4',qty:1,price_per_day:900000,subtotal:2700000}],
    maint:[{id:'m1',item_id:'i2',maintenance_type:'post_event_check',title:'Cek wireless mic',description:'Battery & receiver check',scheduled_date:'2026-09-28',completion_date:null,cost:350000,technician_name:'Andi',status:'in_progress',units:2,created_at:new Date().toISOString()}],
    revenue:[{id:'r1',order_id:'o1',transaction_date:'2026-09-27',amount_recognized:3000000,revenue_type:'unearned_revenue',notes:'DP booking'}]};return this.save(db)}
};
async function apiList(table){if(sb){let query=sb.from(table).select('*');if(!['rental_order_items','revenue_records'].includes(table))query=query.order('created_at',{ascending:false});const {data,error}=await query;if(error)throw error;return data||[]} const d=DemoDB.load();return table==='inventory_items'?d.items:table==='rental_orders'?d.orders:table==='rental_order_items'?d.orderItems:table==='equipment_maintenances'?d.maint:table==='revenue_records'?d.revenue:d.profiles}
async function apiInsert(table,row){if(sb){const {data,error}=await sb.from(table).insert(row).select().single();if(error)throw error;return data}const d=DemoDB.load(),map={inventory_items:'items',rental_orders:'orders',rental_order_items:'orderItems',equipment_maintenances:'maint',revenue_records:'revenue'};row.id=row.id||crypto.randomUUID();d[map[table]].push(row);DemoDB.save(d);return row}
async function apiUpdate(table,id,patch){if(sb){const {data,error}=await sb.from(table).update(patch).eq('id',id).select().single();if(error)throw error;return data}const d=DemoDB.load(),map={inventory_items:'items',rental_orders:'orders',equipment_maintenances:'maint',revenue_records:'revenue'};const a=d[map[table]],x=a.find(v=>v.id===id);Object.assign(x,patch);DemoDB.save(d);return x}
async function apiDelete(table,id){if(sb){const {error}=await sb.from(table).delete().eq('id',id);if(error)throw error;return}const d=DemoDB.load(),map={inventory_items:'items',rental_orders:'orders',rental_order_items:'orderItems',equipment_maintenances:'maint',revenue_records:'revenue'};d[map[table]]=d[map[table]].filter(v=>v.id!==id);DemoDB.save(d)}
async function signIn(email,password){if(sb)return (await sb.auth.signInWithPassword({email,password})).data.session;return {user:{id:'demo',email, user_metadata:{full_name:'MauRent Demo',role:'admin'}}}}
async function signUp(full_name,role,email,password){if(sb)return (await sb.auth.signUp({email,password,options:{data:{full_name,role}}}));return {data:{user:{id:'demo',email,user_metadata:{full_name,role}}}}}
async function signOut(){if(sb)await sb.auth.signOut()}
async function getSession(){if(sb)return (await sb.auth.getSession()).data.session;return null}
async function getProfile(user){if(!user)return null;if(sb){const {data}=await sb.from('users_profile').select('*').eq('id',user.id).maybeSingle();return data}return DemoDB.load().profiles[0]}
async function createRental(order,items){if(sb){const {data:ord,error}=await sb.from('rental_orders').insert(order).select().single();if(error)throw error;const rows=items.map(x=>({...x,order_id:ord.id}));const {error:e2}=await sb.from('rental_order_items').insert(rows);if(e2)throw e2;return ord}const d=DemoDB.load();order.id=crypto.randomUUID();d.orders.push(order);items.forEach(x=>d.orderItems.push({...x,id:crypto.randomUUID(),order_id:order.id}));items.forEach(x=>{const i=d.items.find(v=>v.id===x.item_id);i.rented_stock+=x.qty});DemoDB.save(d);return order}
async function setMaintenanceStatus(m,status){const all=await apiList('equipment_maintenances');const old=all.find(x=>x.id===m.id);const delta=status==='in_progress'?(old?.status==='in_progress'?0:(m.units||1)):(old?.status==='in_progress'&&status==='completed'?-(m.units||1):0);if(sb){const item=(await sb.from('inventory_items').select('*').eq('id',m.item_id).single()).data;if(delta>0 && item.maintenance_stock+delta>item.total_stock-item.rented_stock)throw new Error('Unit maintenance melebihi stok tersedia');await apiUpdate('equipment_maintenances',m.id,{status,completion_date:status==='completed'?new Date().toISOString().slice(0,10):null});await apiUpdate('inventory_items',m.item_id,{maintenance_stock:item.maintenance_stock+delta});}else{const d=DemoDB.load(),mm=d.maint.find(x=>x.id===m.id),it=d.items.find(x=>x.id===m.item_id);mm.status=status;if(status==='completed')mm.completion_date=new Date().toISOString().slice(0,10);it.maintenance_stock=Math.max(0,it.maintenance_stock+delta);it.status=it.maintenance_stock>=it.total_stock?'maintenance':'ready';DemoDB.save(d)}}
