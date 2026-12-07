document.querySelectorAll('[data-copy]').forEach(function(b){b.addEventListener('click',function(){
  var t=document.querySelector(b.getAttribute('data-copy')).textContent.trim();
  var done=function(){var o=b.textContent;b.textContent=b.getAttribute('data-done');setTimeout(function(){b.textContent=o},1400)};
  if(navigator.clipboard){navigator.clipboard.writeText(t).then(done)}else{var r=document.createRange();r.selectNodeContents(document.querySelector(b.getAttribute('data-copy')));var s=getSelection();s.removeAllRanges();s.addRange(r);document.execCommand('copy');done()}
})});
fetch('https://api.github.com/repos/sm1ee/PoolBar/releases/latest').then(function(r){return r.ok?r.json():null}).then(function(j){
  if(!j||!j.tag_name)return;
  document.querySelectorAll('[data-version]').forEach(function(e){e.textContent=j.tag_name});
  var a=(j.assets||[]).filter(function(x){return /\.dmg$/.test(x.name)})[0];
  if(a)document.querySelectorAll('[data-dmg]').forEach(function(e){e.href=a.browser_download_url});
}).catch(function(){});
