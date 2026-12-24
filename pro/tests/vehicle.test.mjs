import test from 'node:test';
import assert from 'node:assert/strict';
import {mapDvsa,makeHandler} from '../vehicle/edge-function/handler.mjs';
const id='11111111-1111-4111-8111-111111111111',user='22222222-2222-4222-8222-222222222222',origin='https://dealer.example.invalid',vehicle={status:200,registration:'TEST01',make:'Ford',model:'Puma'};
const official={registration:'TEST01',make:'FORD',model:'PUMA',motTests:[{completedDate:'2026-12-20T10:30:00',testResult:'FAILED',odometerValue:10000,odometerUnit:'MI',defects:[{type:'MAJOR',text:'Example',dangerous:false}]},{completedDate:'2026-03-01',testResult:'PASSED',expiryDate:'2027-02-28',odometerUnit:'KM',odometerValue:16093}]};
const vals={PREPTRACK_ORIGIN:origin,SUPABASE_URL:'https://db.example.invalid',SUPABASE_ANON_KEY:'public-test-key',SUPABASE_SERVICE_ROLE_KEY:'server-test-key'};
const res=(data,status=200)=>Response.json(data,{status});
function fixture(overrides={}){const calls=[];const fetcher=async (url,o)=>{
 calls.push({url,method:o.method||'GET',body:o.body});
 if(url.includes('/auth/v1/user'))return res({id:user},overrides.userStatus||200);
 if(url.includes('/pt_staff?'))return res([{role:overrides.role||'admin',active:overrides.active!==false}]);
 if(url.endsWith('/pt_begin_vehicle_check'))return res(overrides.claim||vehicle);
 if(url.endsWith('/preptrack_dvsa_lookup'))return res(overrides.provider||{status:200,vehicle:official});
 if(url.endsWith('/pt_save_vehicle_check'))return res(overrides.saved||{status:200});
 throw Error('Unexpected endpoint');
 };return {calls,handler:makeHandler({env:k=>vals[k],fetcher})}}
const request=(data={id},opts={})=>new Request(origin+'/test',{method:'POST',headers:{origin,authorization:'Bearer test-jwt','content-type':'application/json',...(opts.headers||{})},body:JSON.stringify(data)});
test('official data latest failure, previous expiry, mileage units and recall caveat',()=>{const v=mapDvsa(official,vehicle);assert.equal(v.mot_status,'FAILED');assert.equal(v.mot_expiry,'2027-02-28');assert.equal(v.last_mot_mileage,10000);assert.equal(v.mot_history[1].miles,10000);assert.match(v.recall_caveat,/verify recalls separately/i);assert.equal(mapDvsa({...official,registration:'OTHER'},vehicle),null);assert.equal(mapDvsa({...official,model:'Fiesta'},vehicle),null)});
test('admin verified lookup saves exactly once',async()=>{const {calls,handler}=fixture();const r=await handler(request());assert.equal(r.status,200);assert.equal(calls.filter(x=>x.url.endsWith('/pt_save_vehicle_check')).length,1);const payload=JSON.parse(calls.at(-1).body);assert.equal(payload.p_result.mot_expiry,'2027-02-28');assert.equal(payload.p_result.recall,undefined);assert.equal(payload.p_actor_id,user)});
for(const [name,opts,status] of [['ordinary staff denied',{role:'staff'},403],['inactive admin denied',{active:false},403],['invalid user denied',{userStatus:401},401],['sold/unknown stock denied',{claim:{status:404,error:'No stock'}},404],['rate limit enforced',{claim:{status:429,error:'Too fast'}},429],['provider no data',{provider:{status:404,error:'No record'}},404],['provider rate limit',{provider:{status:429,error:'Provider limit'}},429],['identity mismatch refused',{provider:{status:200,vehicle:{...official,registration:'OTHER'}}},409]]){
 test(name,async()=>{const {calls,handler}=fixture(opts);const r=await handler(request());assert.equal(r.status,status);assert.equal(calls.some(x=>x.url.endsWith('/pt_save_vehicle_check')),false)})}
test('unknown registration-only request rejected',async()=>{const {calls,handler}=fixture();const r=await handler(request({registration:'TEST01'}));assert.equal(r.status,400);assert.equal(calls.some(x=>x.url.endsWith('/preptrack_dvsa_lookup')),false)});
test('other origin forbidden before authentication',async()=>{const {calls,handler}=fixture();const r=await handler(request({id},{headers:{origin:'https://other.example.invalid'}}));assert.equal(r.status,403);assert.equal(calls.length,0)});
test('invalid date and mileage not invented',()=>{const v=mapDvsa({...official,motTests:[{completedDate:'2027-02-30',testResult:'PASSED',expiryDate:'2027-02-30'},{completedDate:'2026-12-20',testResult:'PASSED',expiryDate:'bad',odometerUnit:'MI',odometerValue:'',odometerResultType:'UNREADABLE'}]},vehicle);assert.equal(v.mot_history.length,1);assert.equal(v.mot_expiry,null);assert.equal(v.last_mot_mileage,null)});
