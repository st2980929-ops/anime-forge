#!/bin/bash
# AnimeForge 一键安装脚本

set -e
cd "$(dirname "$0")"

G='\033[0;32m'; B='\033[0;34m'; Y='\033[1;33m'; R='\033[0;31m'; N='\033[0m'
step() { printf "\n${B}▶ %s${N}\n" "$1"; }
ok()   { printf "${G}  ✓ %s${N}\n" "$1"; }
warn() { printf "${Y}  ⚠ %s${N}\n" "$1"; }
die()  { printf "${R}\n✗ %s${N}\n按回车关闭..." "$1"; read; exit 1; }

clear
cat <<'EOF'

  ╔══════════════════════════════════════╗
  ║   🎬  AnimeForge 安装向导             ║
  ║   首次安装约 5-10 分钟                ║
  ╚══════════════════════════════════════╝

EOF

# Homebrew
step "1/5 检查 Homebrew"
if ! command -v brew &> /dev/null; then
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" || die "Homebrew 安装失败"
    [[ "$(uname -m)" == "arm64" ]] && eval "$(/opt/homebrew/bin/brew shellenv)"
fi
ok "Homebrew 就绪"

# 系统组件
step "2/5 安装系统组件 ffmpeg/python/node"
for pkg in ffmpeg python@3.11 node; do
    brew list "$pkg" &>/dev/null || brew install "$pkg" || die "$pkg 失败"
    ok "$pkg"
done
command -v pnpm &>/dev/null || npm install -g pnpm
ok "pnpm 就绪"

# 后端
step "3/5 配置后端"
mkdir -p backend/core backend/output backend/assets/bgm
cd backend

cat > requirements.txt <<'REQ'
fastapi
uvicorn[standard]
openai
moviepy==1.0.3
pillow
sse-starlette
python-multipart
python-dotenv
REQ

cat > config.py <<'PY'
import os
from dotenv import load_dotenv
load_dotenv()
OPENAI_API_KEY = os.getenv("OPENAI_API_KEY", "")
STYLE_PRESETS = {
    "realistic": "photorealistic, cinematic film still, shot on ARRI Alexa, 85mm lens, shallow depth of field, natural lighting, highly detailed, 8k, color graded, film grain",
    "anime": "anime style, studio ghibli, beautiful detailed, cinematic lighting",
    "ink": "Chinese ink painting style, traditional, elegant, misty",
}
VIDEO_WIDTH = 1280
VIDEO_HEIGHT = 720
FPS = 24
TEXT_MODEL = "gpt-4o-mini"
IMAGE_MODEL = "gpt-image-1"
TTS_MODEL = "tts-1-hd"
OUTPUT_DIR = os.path.join(os.path.dirname(__file__), "output")
PY

touch core/__init__.py

cat > core/script.py <<'PY'
import json
from openai import OpenAI
from config import OPENAI_API_KEY, TEXT_MODEL
client = OpenAI(api_key=OPENAI_API_KEY)
SYSTEM_PROMPT = """你是电影分镜师。根据剧情输出 JSON 分镜：
每个镜头: id, duration(3-6秒), image_prompt(英文写实详细描述), dialogue(中文可空), narration(中文可空), shot_type
只输出: {"scenes":[...]}"""
def generate_storyboard(plot, num_scenes=6, style_hint=""):
    resp = client.chat.completions.create(
        model=TEXT_MODEL,
        messages=[{"role":"system","content":SYSTEM_PROMPT},
                  {"role":"user","content":f"剧情：{plot}\n风格：{style_hint}\n生成 {num_scenes} 个镜头"}],
        response_format={"type":"json_object"}, temperature=0.8)
    return json.loads(resp.choices[0].message.content)
PY

cat > core/image.py <<'PY'
import os, base64
from openai import OpenAI
from config import OPENAI_API_KEY, IMAGE_MODEL, STYLE_PRESETS
client = OpenAI(api_key=OPENAI_API_KEY)
def generate_image(prompt, save_path, style="realistic"):
    full = f"{prompt}. Style: {STYLE_PRESETS.get(style, STYLE_PRESETS['realistic'])}"
    resp = client.images.generate(model=IMAGE_MODEL, prompt=full, size="1536x1024", quality="high", n=1)
    img = base64.b64decode(resp.data[0].b64_json)
    os.makedirs(os.path.dirname(save_path), exist_ok=True)
    with open(save_path, "wb") as f: f.write(img)
    return save_path
PY

cat > core/voice.py <<'PY'
import os
from openai import OpenAI
from config import OPENAI_API_KEY, TTS_MODEL
client = OpenAI(api_key=OPENAI_API_KEY)
def generate_voice(text, save_path, voice="nova"):
    if not text.strip(): return None
    os.makedirs(os.path.dirname(save_path), exist_ok=True)
    resp = client.audio.speech.create(model=TTS_MODEL, voice=voice, input=text)
    resp.stream_to_file(save_path)
    return save_path
PY

cat > core/editor.py <<'PY'
import os, glob, random
from moviepy.editor import (ImageClip, AudioFileClip, CompositeVideoClip,
    CompositeAudioClip, concatenate_videoclips, TextClip, ColorClip, afx)
from config import VIDEO_WIDTH, VIDEO_HEIGHT, FPS

def ken_burns(image_path, duration):
    clip = ImageClip(image_path).set_duration(duration).resize(height=VIDEO_HEIGHT + 120)
    zoom = random.choice([lambda t: 1 + 0.03*t, lambda t: 1.12 - 0.025*t])
    clip = clip.resize(zoom).set_position("center")
    bg = ColorClip(size=(VIDEO_WIDTH, VIDEO_HEIGHT), color=(0,0,0), duration=duration)
    return CompositeVideoClip([bg, clip], size=(VIDEO_WIDTH, VIDEO_HEIGHT))

def make_subtitle(text, duration):
    if not text.strip(): return None
    try:
        return TextClip(text, fontsize=40, color='white', font='PingFang-SC',
            stroke_color='black', stroke_width=2,
            size=(VIDEO_WIDTH-120, None), method='caption'
        ).set_duration(duration).set_position(('center', VIDEO_HEIGHT-140))
    except:
        return TextClip(text, fontsize=40, color='white',
            stroke_color='black', stroke_width=2,
            size=(VIDEO_WIDTH-120, None), method='caption'
        ).set_duration(duration).set_position(('center', VIDEO_HEIGHT-140))

def compose_video(scenes, output_path, bgm_dir=None):
    clips = []
    for sc in scenes:
        duration = sc['duration']
        vp = sc.get('voice_path')
        if vp and os.path.exists(vp):
            duration = max(duration, AudioFileClip(vp).duration + 0.5)
        video = ken_burns(sc['image_path'], duration)
        text = sc.get('dialogue') or sc.get('narration') or ''
        sub = make_subtitle(text, duration)
        if sub: video = CompositeVideoClip([video, sub])
        if vp and os.path.exists(vp):
            video = video.set_audio(AudioFileClip(vp))
        video = video.fadein(0.4).fadeout(0.4)
        clips.append(video)
    final = concatenate_videoclips(clips, method="compose")
    if bgm_dir and os.path.exists(bgm_dir):
        bgms = glob.glob(f"{bgm_dir}/*.mp3") + glob.glob(f"{bgm_dir}/*.wav")
        if bgms:
            bgm = AudioFileClip(random.choice(bgms)).volumex(0.12)
            bgm = afx.audio_loop(bgm, duration=final.duration)
            final = final.set_audio(CompositeAudioClip([final.audio, bgm]))
    os.makedirs(os.path.dirname(output_path), exist_ok=True)
    final.write_videofile(output_path, fps=FPS, codec='libx264', audio_codec='aac', threads=4)
    return output_path
PY

cat > main.py <<'PY'
import os, json, uuid, asyncio, sqlite3
from datetime import datetime
from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles
from sse_starlette.sse import EventSourceResponse
from pydantic import BaseModel
from concurrent.futures import ThreadPoolExecutor
from core import script, image, voice, editor
from config import OUTPUT_DIR

app = FastAPI()
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])
os.makedirs(OUTPUT_DIR, exist_ok=True)
app.mount("/static", StaticFiles(directory=OUTPUT_DIR), name="static")

DB = os.path.join(OUTPUT_DIR, "projects.db")
def db():
    c = sqlite3.connect(DB); c.row_factory = sqlite3.Row; return c
with db() as c:
    c.execute("""CREATE TABLE IF NOT EXISTS projects(
        id TEXT PRIMARY KEY, plot TEXT, style TEXT, voice TEXT,
        status TEXT, video_path TEXT, storyboard TEXT, created_at TEXT)""")

TASKS = {}
executor = ThreadPoolExecutor(max_workers=2)

class GenReq(BaseModel):
    plot: str
    num_scenes: int = 6
    style: str = "realistic"
    voice: str = "nova"

def run_pipeline(task_id, req):
    def log(stage, msg, percent):
        TASKS[task_id]["progress"].append({"stage": stage, "msg": msg, "percent": percent})
    try:
        proj_dir = os.path.join(OUTPUT_DIR, task_id)
        os.makedirs(proj_dir, exist_ok=True)
        log("script", "生成分镜...", 5)
        sb = script.generate_storyboard(req.plot, req.num_scenes, req.style)
        scenes = sb["scenes"]
        log("script", f"分镜完成 ({len(scenes)} 镜头)", 15)
        total = len(scenes)
        for i, sc in enumerate(scenes):
            sid = sc["id"]
            log("image", f"生成画面 {i+1}/{total}", 15 + int(50*i/total))
            ip = os.path.join(proj_dir, f"img_{sid}.png")
            image.generate_image(sc["image_prompt"], ip, req.style)
            sc["image_path"] = ip
            text = sc.get("dialogue") or sc.get("narration") or ""
            if text.strip():
                log("voice", f"配音 {i+1}/{total}", 65 + int(15*i/total))
                vp = os.path.join(proj_dir, f"voice_{sid}.mp3")
                voice.generate_voice(text, vp, req.voice)
                sc["voice_path"] = vp
        log("edit", "剪辑合成中...", 85)
        out = os.path.join(proj_dir, "final.mp4")
        editor.compose_video(scenes, out, bgm_dir=os.path.join(os.path.dirname(__file__), "assets/bgm"))
        with db() as c:
            c.execute("INSERT INTO projects VALUES (?,?,?,?,?,?,?,?)",
                (task_id, req.plot, req.style, req.voice, "done",
                 f"/static/{task_id}/final.mp4", json.dumps(scenes, ensure_ascii=False),
                 datetime.now().isoformat()))
        log("done", "完成！", 100)
        TASKS[task_id]["video"] = f"/static/{task_id}/final.mp4"
        TASKS[task_id]["done"] = True
    except Exception as e:
        log("error", f"出错: {e}", -1)
        TASKS[task_id]["done"] = True
        TASKS[task_id]["error"] = str(e)

@app.post("/api/generate")
def start(req: GenReq):
    tid = uuid.uuid4().hex[:12]
    TASKS[tid] = {"progress": [], "done": False, "video": None}
    executor.submit(run_pipeline, tid, req)
    return {"task_id": tid}

@app.get("/api/progress/{tid}")
async def prog(tid: str):
    async def gen():
        last = 0
        while True:
            if tid not in TASKS:
                yield {"data": json.dumps({"error":"not found"})}; return
            t = TASKS[tid]
            while last < len(t["progress"]):
                yield {"data": json.dumps(t["progress"][last])}; last += 1
            if t["done"]:
                yield {"data": json.dumps({"stage":"finished","video":t.get("video"),"error":t.get("error")})}
                return
            await asyncio.sleep(0.5)
    return EventSourceResponse(gen())

@app.get("/api/projects")
def lst():
    with db() as c:
        rows = c.execute("SELECT id,plot,style,video_path,created_at FROM projects ORDER BY created_at DESC").fetchall()
    return [dict(r) for r in rows]

if __name__ == "__main__":
    import uvicorn
    uvicorn.run(app, host="127.0.0.1", port=8765)
PY

python3.11 -m venv venv
source venv/bin/activate
pip install --upgrade pip --quiet
pip install -r requirements.txt --quiet || die "Python 依赖失败"
deactivate
cd ..
ok "后端完成"

# 前端
step "4/5 配置前端"
mkdir -p frontend
cd frontend

cat > package.json <<'JSON'
{
  "name": "anime-forge",
  "version": "1.0.0",
  "scripts": {
    "dev": "next dev",
    "build": "next build",
    "start": "next start"
  },
  "dependencies": {
    "next": "14.2.5",
    "react": "18.3.1",
    "react-dom": "18.3.1"
  }
}
JSON

cat > next.config.js <<'JS'
module.exports = {};
JS

mkdir -p pages
cat > pages/index.js <<'JSX'
import { useState } from 'react';

const API = "http://127.0.0.1:8765";

export default function Home() {
  const [plot, setPlot] = useState("深夜的东京街头，失业的程序员在便利店遇到一只会说话的黑猫，黑猫告诉他一个改变命运的秘密");
  const [style, setStyle] = useState("realistic");
  const [num, setNum] = useState(6);
  const [voice, setVoice] = useState("nova");
  const [running, setRunning] = useState(false);
  const [logs, setLogs] = useState([]);
  const [pct, setPct] = useState(0);
  const [video, setVideo] = useState(null);

  async function go() {
    setRunning(true); setLogs([]); setPct(0); setVideo(null);
    const r = await fetch(`${API}/api/generate`, {
      method:'POST', headers:{'Content-Type':'application/json'},
      body: JSON.stringify({plot, num_scenes:+num, style, voice})
    });
    const {task_id} = await r.json();
    const sse = new EventSource(`${API}/api/progress/${task_id}`);
    sse.onmessage = e => {
      const d = JSON.parse(e.data);
      if (d.stage === 'finished') {
        if (d.video) setVideo(API + d.video);
        setRunning(false); sse.close(); return;
      }
      setLogs(p => [...p, d]);
      if (d.percent >= 0) setPct(d.percent);
    };
    sse.onerror = () => { setRunning(false); sse.close(); };
  }

  const S = {
    page: {minHeight:'100vh', background:'linear-gradient(135deg,#1e3a8a,#581c87)', padding:40, fontFamily:'system-ui'},
    card: {maxWidth:800, margin:'0 auto', background:'rgba(255,255,255,0.95)', borderRadius:16, padding:32, marginBottom:20, boxShadow:'0 20px 60px rgba(0,0,0,0.3)'},
    h1: {fontSize:32, fontWeight:'bold', margin:0, color:'#1e293b'},
    label: {display:'block', fontSize:14, fontWeight:600, marginBottom:8, marginTop:16, color:'#334155'},
    textarea: {width:'100%', padding:12, borderRadius:8, border:'1px solid #cbd5e1', fontSize:14, minHeight:100, fontFamily:'inherit', boxSizing:'border-box'},
    row: {display:'grid', gridTemplateColumns:'1fr 1fr 1fr', gap:12, marginTop:16},
    select: {width:'100%', padding:10, borderRadius:8, border:'1px solid #cbd5e1', fontSize:14},
    btn: {width:'100%', padding:16, marginTop:24, background:'linear-gradient(90deg,#3b82f6,#a855f7)', color:'white', border:'none', borderRadius:12, fontSize:16, fontWeight:'bold', cursor:'pointer'},
    btnDis: {opacity:0.5, cursor:'not-allowed'},
    bar: {height:8, background:'#e2e8f0', borderRadius:4, overflow:'hidden', marginBottom:12},
    fill: {height:'100%', background:'linear-gradient(90deg,#3b82f6,#a855f7)', width:pct+'%', transition:'width 0.3s'},
    log: {fontSize:13, padding:'4px 0', color:'#475569', fontFamily:'monospace'},
  };

  return (
    <div style={S.page}>
      <div style={S.card}>
        <h1 style={S.h1}>🎬 AnimeForge</h1>
        <p style={{color:'#64748b', margin:'8px 0 0'}}>剧情 → AI 短片</p>
        
        <label style={S.label}>📝 剧情大纲</label>
        <textarea style={S.textarea} value={plot} onChange={e=>setPlot(e.target.value)} disabled={running}/>
        
        <div style={S.row}>
          <div>
            <label style={S.label}>🎨 风格</label>
            <select style={S.select} value={style} onChange={e=>setStyle(e.target.value)} disabled={running}>
              <option value="realistic">写实电影</option>
              <option value="anime">日系动漫</option>
              <option value="ink">国风水墨</option>
            </select>
          </div>
          <div>
            <label style={S.label}>🎬 镜头数</label>
            <select style={S.select} value={num} onChange={e=>setNum(e.target.value)} disabled={running}>
              {[4,6,8,10].map(n=><option key={n} value={n}>{n}</option>)}
            </select>
          </div>
          <div>
            <label style={S.label}>🎙️ 配音</label>
            <select style={S.select} value={voice} onChange={e=>setVoice(e.target.value)} disabled={running}>
              <option value="nova">Nova 女声</option>
              <option value="shimmer">Shimmer 温柔</option>
              <option value="onyx">Onyx 男声</option>
              <option value="echo">Echo 中性</option>
            </select>
          </div>
        </div>
        
        <button style={{...S.btn, ...(running?S.btnDis:{})}} onClick={go} disabled={running}>
          {running ? '⏳ 生成中...' : '✨ 开始生成'}
        </button>
      </div>

      {(running || logs.length>0) && (
        <div style={S.card}>
          <div style={{display:'flex', justifyContent:'space-between', marginBottom:12}}>
            <strong>📊 进度</strong><span>{pct}%</span>
          </div>
          <div style={S.bar}><div style={S.fill}/></div>
          <div style={{maxHeight:200, overflowY:'auto'}}>
            {logs.map((l,i)=><div key={i} style={{...S.log, color: l.percent<0?'#dc2626':'#475569'}}>[{l.stage}] {l.msg}</div>)}
          </div>
        </div>
      )}

      {video && (
        <div style={S.card}>
          <strong>🎉 完成</strong>
          <video src={video} controls style={{width:'100%', marginTop:12, borderRadius:8}}/>
          <a href={video} download style={{display:'inline-block', marginTop:12, padding:'10px 20px', background:'#3b82f6', color:'white', textDecoration:'none', borderRadius:8}}>下载视频</a>
        </div>
      )}
    </div>
  );
}
JSX

pnpm install --silent || die "前端依赖失败"
cd ..
ok "前端完成"

# API Key
step "5/5 配置 OpenAI API Key"
if [[ -f backend/.env ]] && grep -q "sk-" backend/.env; then
    ok "API Key 已配置"
else
    echo ""
    echo "  📝 请输入你的 OpenAI API Key (sk-开头)"
    echo "  获取地址: https://platform.openai.com/api-keys"
    printf "  > "
    read api_key
    [[ -z "$api_key" ]] && api_key="sk-请稍后修改"
    echo "OPENAI_API_KEY=$api_key" > backend/.env
    ok "已保存"
fi

cat <<'EOF'

  ╔══════════════════════════════════════╗
  ║   ✅  安装完成！                      ║
  ║   运行命令启动:                       ║
  ║                                      ║
  ║       bash start.sh                  ║
  ║                                      ║
  ╚══════════════════════════════════════╝

EOF
