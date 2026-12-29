/* PrepTrack device-local offline data. No credentials, staff details, photos or notes. */
(()=>{'use strict';
const DAY=86400000,KEY='device',DB='preptrack-offline-v1',STAGES=['On Site','Pre Sales Check','MOT','Service Requirements','Damage Check','Valeting','Advertised with Pictures'],STATUSES=['Pending','In Progress','Completed'];
let opening;
function open(){return opening ||= new Promise((resolve,reject)=>{const r=indexedDB.open(DB,1);r.onupgradeneeded=()=>r.result.createObjectStore('state');r.onsuccess=()=>resolve(r.result);r.onerror=()=>reject(r.error);r.onblocked=()=>reject(Error('Offline storage blocked'));});}
async function read(){const db=await open();return new Promise((resolve,reject)=>{const tx=db.transaction('state','readonly'),r=tx.objectStore('state').get(KEY);r.onsuccess=()=>resolve(r.result||null);r.onerror=()=>reject(r.error);});}
async function change(fn){const db=await open();return new Promise((resolve,reject)=>{const tx=db.transaction('state','readwrite'),s=tx.objectStore('state'),r=s.get(KEY);let next,err;tx.oncomplete=()=>resolve(next);tx.onabort=()=>reject(err||tx.error||Error('Offline change not saved'));tx.onerror=()=>{};r.onsuccess=()=>{try{next=fn(r.result||null);if(next===null)s.delete(KEY);else s.put(next,KEY);}catch(e){err=e;tx.abort();}};});}
function valid(state,now=Date.now()){return !!state&&!state.locked&&Number.isFinite(state.savedAt)&&state.savedAt<=now&&now-state.savedAt<DAY;}
function eligible(v){return !v.sold&&v.vehicle_status!=='Sold'&&!v.archived_at&&!v.deleted_at;}
function makeSnapshot(rows,tasks){const vehicles=rows.filter(eligible).map(v=>({id:v.id,registration:v.registration,make:v.make,model:v.model,mot_expiry_date:v.mot_expiry_date??null,last_service_date:v.last_service_date??null}));const ids=new Set(vehicles.map(v=>v.id));return {vehicles,tasks:tasks.filter(t=>ids.has(t.vehicle_id)&&STAGES.includes(t.task)&&STATUSES.includes(t.status)).map(t=>({id:t.id,vehicle_id:t.vehicle_id,task:t.task,status:t.status,updated_at:t.updated_at??null}))};}
function queueEdit(state,id,status,now=Date.now()){
 if(state?.syncLease?.until>now)throw Error('Another tab is syncing. Please wait.');
 if(!valid(state,now))throw Error('Offline access expired. Reconnect and sign in.');
 if(!STATUSES.includes(status))throw Error('Invalid status');
 const task=state.tasks.find(t=>t.id===id);if(!task)throw Error('Task not present in saved stock');
 const prior=state.queue.find(q=>q.id===id);if(prior?.conflict)throw Error('This change needs online review first.');
 const base=prior?.base??task.status,stamp=prior?prior.stamp:task.updated_at;
 state.queue=state.queue.filter(q=>q.id!==id);
 if(status!==base)state.queue.push({id,vehicle_id:task.vehicle_id,task:task.task,base,stamp,status,version:crypto.randomUUID(),createdAt:now});
 return state;
}
function syncDecision(q,current,vehicle){if(!vehicle||!eligible(vehicle)||vehicle.id!==q.vehicle_id)return 'inactive';if(!current||current.vehicle_id!==q.vehicle_id||current.task!==q.task)return 'missing';if(current.status===q.status)return 'already';if(current.status!==q.base||(current.updated_at??null)!==q.stamp)return 'conflict';return 'write';}
window.PTOffline={read,change,valid,eligible,makeSnapshot,queueEdit,syncDecision,STAGES,STATUSES};
})();