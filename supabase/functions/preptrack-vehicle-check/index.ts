const origin='https://preptrack-9if.pages.dev';
const headers={'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Headers':'authorization, apikey, content-type, x-client-info','Access-Control-Allow-Methods':'POST, OPTIONS','Cache-Control':'no-store','Content-Type':'application/json','Vary':'Origin'};
const reply=(data:unknown,status=200)=>new Response(JSON.stringify(data),{status,headers});
const norm=(x:unknown)=>String(x??'').toUpperCase().replace(/[^A-Z0-9]/g,'');
const date=(x:unknown)=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x))&&new Date(x).toISOString().slice(0,10)===x?x:null;
Deno.serve(async(req)=>{
 if(req.headers.get('origin')&&req.headers.get('origin')!==origin)return reply({error:'Origin not permitted'},403);
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
 if(req.method!=='POST')return reply({error:'Method not allowed'},405);
 const token=req.headers.get('authorization');if(!token||!/^Bearer [^\s]+\.[^\s]+\.[^\s]+$/.test(token))return reply({error:'Sign in as an administrator'},401);
 let stage='Sign-in verification';
 try{
 const base=Deno.env.get('SUPABASE_URL');
 const pub=JSON.parse(Deno.env.get('SUPABASE_PUBLISHABLE_KEYS')||'{}').default||Deno.env.get('SUPABASE_ANON_KEY');
 if(!base||!pub)return reply({error:'Supabase client configuration missing'},503);
 const auth={apikey:pub,Authorization:token,Accept:'application/json'};
 const user=await fetch(base+'/auth/v1/user',{headers:auth,redirect:'error'});if(!user.ok)return reply({error:'Sign in again'},401);
 const u=await user.json();if(!u.id)return reply({error:'Invalid account'},401);
 stage='Staff permissions';
 const staff=await fetch(base+'/rest/v1/staff?select=role&id=eq.'+encodeURIComponent(u.id),{headers:auth,redirect:'error'});if(!staff.ok)return reply({error:'Staff authorization failed'},403);
 const rows=await staff.json();if(rows.length!==1||rows[0].role!=='admin')return reply({error:'Administrator only'},403);
 const key=Deno.env.get('GETFREECARCHECK_API_KEY');if(!key)return reply({error:'Vehicle provider key not configured in Supabase Edge Function Secrets (GETFREECARCHECK_API_KEY)'},503);
 const body=await req.json();const id=body.id;
 const lookup=id==null && typeof body.registration==='string';
 let v:any;
 if(lookup){v={registration:body.registration};}else{
 if(typeof id!=='string'||!/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(id))return reply({error:'Invalid vehicle ID'},400);
 stage='Active stock lookup';
 const vr=await fetch(base+'/rest/v1/vehicles?select=id,registration,make,model,sold,vehicle_status,deleted_at,archived_at&id=eq.'+encodeURIComponent(id),{headers:auth,redirect:'error'});
 if(!vr.ok)return reply({error:'Stock lookup failed'},502);
 const list=await vr.json();v=list[0];if(!v||v.sold||v.vehicle_status==='Sold'||v.deleted_at||v.archived_at)return reply({error:'Active stock only'},404);}
 const reg=norm(v.registration);if(!/^[A-Z0-9]{2,8}$/.test(reg))return reply({error:'Registration needs review'},422);
 stage='GetFreeCarCheck connection';
 const controller=new AbortController();const timeout=setTimeout(()=>controller.abort(),20000);
 let up:Response;try{up=await fetch('https://api.getfreecarcheck.co.uk/v1/vehicles/'+reg+'/check',{headers:{'X-Api-Key':key,Accept:'application/json'},signal:controller.signal,redirect:'error'});}finally{clearTimeout(timeout);}
 if(!up.ok){const messages:Record<number,string>={401:'Provider API key missing or inactive',402:'Provider monthly lookup allowance used up',404:'No MOT record for this registration',429:'Provider rate limit reached',503:'Provider capacity unavailable'};return reply({error:messages[up.status]||'Vehicle provider returned HTTP '+up.status,provider_status:up.status},up.status===404?404:up.status===429?429:502);}
 stage='GetFreeCarCheck response format';
 const j=await up.json(),d=j.data;if(!d||typeof d!=='object')return reply({error:'Provider returned no vehicle data'},502);
 const car=d.vehicle||{},actualReg=norm(car.registration??car.reg??d.registration??d.reg),make=String(car.make??''),model=String(car.model??'');
 if(lookup && actualReg===reg && make.trim() && model.trim())return reply({registration:reg,make,model,source:'GetFreeCarCheck'});
 if(lookup||actualReg!==reg||norm(make)!==norm(v.make)||norm(model)!==norm(v.model))return reply({error:'Vehicle identity requires review — provider: '+[actualReg,make,model].filter(Boolean).join(' '),provider_vehicle:{registration:actualReg,make,model}},409);
 const expiry=date(car.mot?.expiry??d.mot?.expiry);
 const tests=Array.isArray(d.mot?.tests)?d.mot.tests:[];
 const candidates=tests.filter((t:any)=>t&&typeof t==='object').map((t:any)=>({date:date(t.date),miles:t.miles})).filter((t:any)=>t.date&&t.miles!==null&&t.miles!==undefined&&t.miles!==''&&Number.isInteger(Number(t.miles))&&Number(t.miles)>=0&&Number(t.miles)<=2000000).sort((a:any,b:any)=>b.date.localeCompare(a.date));
 const last=candidates[0]||null;
 const recalls=Array.isArray(d.recalls)?d.recalls:Array.isArray(d.recalls?.recalls)?d.recalls.recalls:null;
 return reply({registration:reg,make,model,checked_at:new Date().toISOString(),mot_expiry:expiry,mot_status:typeof car.mot?.status==='string'?car.mot.status:null,last_mot_mileage:last?Number(last.miles):null,last_mot_date:last?.date??null,possible_recalls:recalls?recalls.length:null,recall_notices:recalls?recalls.filter((x:any)=>x&&typeof x==='object').slice(0,30).map((x:any)=>({reference:String(x.reference??x.recallNumber??'').slice(0,80),description:String(x.description??x.defect??x.reason??'').slice(0,400)})):[],source:'GetFreeCarCheck',recall_caveat:'Model/build-date notices only. Confirm outstanding recalls by VIN with manufacturer.'});
 }catch(e){const kind=e instanceof Error&&e.name==='AbortError'?'request timed out':e instanceof SyntaxError?'invalid JSON':'network or data error';return reply({error:stage+' — '+kind,retryable:true},502);}
});