// No emails until the issuer enables billing AND BILLING_DELIVERY_MODE=live.
const readKey=(env,modern,legacy)=>{try{const k=JSON.parse(env(modern)||'{}').default;if(k)return k}catch{}return env(legacy)||''};
const json=(body,status=200)=>new Response(JSON.stringify(body),{status,headers:{'content-type':'application/json','cache-control':'no-store'}});
function same(a,b){const x=new TextEncoder().encode(a),y=new TextEncoder().encode(b);let diff=x.length^y.length;for(let i=0;i<Math.max(x.length,y.length);i++)diff|=(x[i]||0)^(y[i]||0);return diff===0;}
export function makeBillingHandler({env,fetcher=fetch,clock=()=>Date.now()}){
 const base=()=>env('SUPABASE_URL').replace(/\/$/,'');
 async function db(path,method='GET',body){
  const key=readKey(env,'SUPABASE_SECRET_KEYS','SUPABASE_SERVICE_ROLE_KEY');
  const r=await fetcher(base()+'/rest/v1/'+path,{method,headers:{apikey:key,...(key.startsWith('sb_secret_')?{}:{authorization:'Bearer '+key}),'content-type':'application/json',Prefer:'return=representation'},...(body===undefined?{}:{body:JSON.stringify(body)}),signal:AbortSignal.timeout(15000),redirect:'error'});
  if(!r.ok)throw Error('Database request failed: '+r.status);
  return r.status===204?null:r.json();
 }
 return async req=>{
  if(req.method!=='POST')return json({error:'Method not allowed'},405);
  const secret=env('BILLING_CRON_SECRET');
  if(secret.length<32||!same(req.headers.get('x-billing-secret')||'',secret))return json({error:'Unauthorized'},401);
  if(!base()||!readKey(env,'SUPABASE_SECRET_KEYS','SUPABASE_SERVICE_ROLE_KEY'))return json({error:'Not configured'},503);
  // In test mode do not even generate live ledger entries; staging tests call
  // the RPC in a dedicated rollback-only SQL test.
  if(env('BILLING_DELIVERY_MODE')!=='live')return json({delivery:'Disabled by configuration',sent:0});
  if(!env('RESEND_API_KEY')||!env('BILLING_FROM'))return json({delivery:'Sender not configured',sent:0});
  try{
   const cycle=await db('rpc/pt_billing_cycle','POST',{});
   if(!cycle.enabled)return json({cycle,sent:0});
   const rows=await db('rpc/pt_claim_billing_email','POST',{p_limit:10});
   let sent=0,failed=0;
   for(const row of rows){
    const condition='pt_outbox?id=eq.'+encodeURIComponent(row.id)+'&status=eq.Sending&attempts=eq.'+row.attempts;
    try{
     const response=await fetcher('https://api.resend.com/emails',{method:'POST',headers:{Authorization:'Bearer '+env('RESEND_API_KEY'),'Content-Type':'application/json','Idempotency-Key':'preptrack-'+row.id},body:JSON.stringify({from:env('BILLING_FROM'),to:[row.recipient],subject:row.subject,text:row.message}),signal:AbortSignal.timeout(10000),redirect:'error'});
     if(!response.ok)throw Error('Provider status '+response.status);
     const provider=await response.json();
     if(typeof provider.id!=='string'||!provider.id)throw Error('Provider acceptance not confirmed');
     const updated=await db(condition,'PATCH',{status:'Sent',provider_id:provider.id,sent_at:new Date(clock()).toISOString(),lease_until:null,last_error:null});
     if(updated?.length!==1)throw Error('Delivery status could not be recorded');
     sent++;
     if(row.invoice_id){try{await db('pt_invoice_events','POST',{invoice_id:row.invoice_id,event:'Email accepted by provider'})}catch{/* Sent state is authoritative; audit write failure must not trigger resend. */}}
    }catch(err){
     const old=clock()-Date.parse(row.first_attempt_at||row.created_at)>23*60*60*1000;
     const final=row.attempts>=6||old;
     await db(condition,'PATCH',{status:final?'Failed':'Retry',last_error:String(err instanceof Error?err.message:err).slice(0,180),lease_until:null,next_attempt_at:new Date(clock()+Math.min(360,Math.pow(2,row.attempts)*10)*60000).toISOString()});
     failed++;
    }
   }
   return json({cycle,sent,failed});
  }catch{return json({error:'Billing job failed; inspect owner project logs'},500)}
 };
}
