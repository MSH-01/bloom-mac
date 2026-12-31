import re
src=open('make.py').read().split("jobs=[]")[0]
exec(src)
CSS=CSS+".s{box-shadow:0 0 0 .5px rgba(0,0,0,.55),0 2px 8px rgba(0,0,0,.18),0 28px 64px rgba(0,0,0,.45)}"
D=OUT+"/On wallpaper"; os.makedirs(D,exist_ok=True)
jobs=[(f'<img src="file://{T}/html/wall.png" style="position:absolute;left:0;top:0;width:1440px;height:900px">'+win(n,"s").replace("top:126px","top:76px"),f"{D}/{i:02d} {n}.png",1440,900,n+"-b") for i,(n,*_) in enumerate(S,1)]
with ThreadPoolExecutor(4) as x: list(x.map(lambda j: shot(*j),jobs))
