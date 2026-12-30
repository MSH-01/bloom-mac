#!/usr/bin/env python3
"""Builds resources/films.json: every stock and paper the Film Lab knows, resampled to one grid.
Usage: build_films.py SPEKTRAFILM_PROFILES_DIR BASIS_JSON BW_JSON GRAIN_JSON PROCESS_JSON
Colour data: spektrafilm profiles by Andrea Volpato, CC BY-SA 4.0 (see resources/FILM_DATA_LICENSE.txt).
Black and white: digitised from the vector graphs in Kodak and Ilford datasheets."""
import json, sys
import numpy as np
prof, basis, bwf, grainf, procf = sys.argv[1:6]
B, BW, G, P = (json.load(open(f)) for f in (basis, bwf, grainf, procf))
wl = np.array(B['wl']); LE = np.linspace(-3, 4, 128)
r5 = lambda a: [float('%.5g' % v) for v in np.asarray(a, float).ravel()]
def rs(w, col, fill=None):
    col = np.array([np.nan if v is None else v for v in col], float); ok = np.isfinite(col)
    return np.interp(wl, np.array(w)[ok], col[ok], left=fill, right=fill)
def cols(m): return [list(c) for c in zip(*m)]

def colour(id):
    d = json.load(open(f'{prof}/{id}.json')); i, d = d['info'], d['data']; w = d['wavelengths']
    return dict(sens=r5([10 ** rs(w, c, -9) for c in cols(d['log_sensitivity'])]), dye=r5([rs(w, c) for c in cols(d['channel_density'])]),
                base=r5(rs(w, d['base_density'])), curves=r5([np.interp(LE, d['log_exposure'], c) for c in cols(d['density_curves'])]),
                slide=i['type'] != 'negative', light=i['reference_illuminant'] if i['reference_illuminant'] in ('D55', 'T') else 'D55',
                view=i['viewing_illuminant'], mono=False)
N = BW['films']; W = N['trix_400']['spectral_sensitivity']['wavelengths_nm']
def silver(id, spec, wedge):
    f = N[id]; pts = np.array(f['characteristic']['points'], float); x, y = pts.T; fog = y.min(); y = np.maximum.accumulate(y - fog)
    speed = np.interp(0.1, y, x)            # ISO speed point: 0.1 above fog
    x = x - speed - 1.05                    # the metered grey sits about 1.05 log units above it
    s = f['spectral_sensitivity'][spec]
    lamp = (wl * 1e-9) ** -5 / (np.exp(1.4388e-2 / (wl * 1e-9 * 2850)) - 1)
    s = 10 ** rs(W, s, -9) / (lamp / lamp.max() if wedge else 1); s = np.where((wl < 390) | (wl > 690), 0, s) # estimate: Ilford prints no units, read as log
    slope = (y[-1] - y[-3]) / (x[-1] - x[-3]); x2 = np.append(x, x[-1] + np.array([.3, .8, 2.])); y2 = np.append(y, y[-1] + slope * np.array([.22, .4, .5])) # shoulder past the plot: estimate
    c = np.interp(LE, x2, y2, left=0)
    return dict(sens=r5(np.tile(s / s.max(), 3)), dye=r5(np.full(123, 1 / 3)), base=r5(np.full(41, fog)), curves=r5(np.tile(c, 3)), slide=False, light='D55', view='D50', mono=True)
def developed(id): # the same film at each published development time, on the exposure scale of the normal one
    f = N[id]['characteristic']; x, y = np.array(f['points'], float).T
    x0 = np.interp(0.1, np.maximum.accumulate(y - y.min()), x) + 1.05
    times = {f['normal']: f['points'], **(f['other_times'] or {})}; out = []
    listed = {m['time']: m['stops'] for m in P['push'].get(id, []) if m['time'] in times}
    for t, stops in listed.items():
        if t == f['normal']: continue # stops count from the curve the app uses as normal
        x, y = np.array(times[t], float).T; x = x - x0; y = np.maximum.accumulate(y - y.min())
        slope = (y[-1] - y[-3]) / (x[-1] - x[-3]); x = np.append(x, x[-1] + np.array([.3, .8, 2.])); y = np.append(y, y[-1] + slope * np.array([.22, .4, .5]))
        out.append((round(stops - listed[f['normal']], 2), np.interp(LE, x, y, left=0)))
    out.sort(key=lambda t: t[0])
    return out
def pushes(id, d):
    if id in SPEC: got = developed(id)
    elif id == 'kodak_portra_800': got = [(n, np.reshape(colour(f'{id}_push{n}')['curves'], (3, 128))) for n in (1, 2)]
    else: got = []
    now = np.reshape(d['curves'], (3, 128))
    got = [(s, np.broadcast_to(c, (3, 128))) for s, c in got if s != 0] + [(0, now)] if got else []
    got.sort(key=lambda t: t[0])
    return dict(dev=[float(s) for s, _ in got], devs=r5(np.concatenate([c.ravel() for _, c in got]))) if len(got) > 1 else {}
def half(g): x, y = np.array(BW['papers']['multigrade_iv_rc']['characteristic']['grades'][g], float).T; return np.interp(.7, np.maximum.accumulate(y), x)
def multigrade(g):
    c = np.array(BW['papers']['multigrade_iv_rc']['characteristic']['grades'][g], float); x, y = c.T
    x = x - np.interp(.7, np.maximum.accumulate(y), x)
    return dict(sens=r5(np.ones(123)), dye=r5(np.full(123, 1 / 3)), base=r5(np.full(41, .05)), curves=r5(np.tile(np.interp(LE, x, y), 3)), slide=False, light='D55', view='D50', mono=True)

FILMS = [ # id, name, family, ISO, note, default paper, builder
 ('kodak_portra_160','Portra 160','Colour negative',160,'Soft skin, quiet colour','kodak_portra_endura'),
 ('kodak_portra_400','Portra 400','Colour negative',400,'Warm, forgiving, the modern classic','kodak_portra_endura'),
 ('kodak_portra_800','Portra 800','Colour negative',800,'Richer and grittier, for low light','kodak_portra_endura'),
 ('kodak_ektar_100','Ektar 100','Colour negative',100,'Fine grain, saturated reds and blues','kodak_supra_endura'),
 ('kodak_gold_200','Gold 200','Colour negative',200,'Golden holiday snapshots','kodak_ektacolor_edge'),
 ('kodak_ultramax_400','UltraMax 400','Colour negative',400,'Punchy, everyday, a little rough','kodak_ektacolor_edge'),
 ('fujifilm_pro_400h','Pro 400H','Colour negative',400,'Cool, airy, minty greens','fujifilm_crystal_archive_typeii'),
 ('fujifilm_xtra_400','X-TRA 400','Colour negative',400,'Superia: cool shadows, vivid greens','fujifilm_crystal_archive_typeii'),
 ('fujifilm_c200','C200','Colour negative',200,'Budget Fuji, gentle and green','fujifilm_crystal_archive_typeii'),
 ('kodak_kodachrome_64','Kodachrome 64','Slide',64,'Deep reds, the look of the magazines',''),
 ('kodak_ektachrome_100','Ektachrome E100','Slide',100,'Clean, neutral, slightly cool',''),
 ('fujifilm_velvia_100','Velvia 100','Slide',100,'Intense landscapes, inky blacks',''),
 ('fujifilm_provia_100f','Provia 100F','Slide',100,'Accurate and crisp',''),
 ('kodak_vision3_50d','Vision3 50D','Cinema',50,'Daylight cinema, finest grain','kodak_2383'),
 ('kodak_vision3_250d','Vision3 250D','Cinema',250,'Daylight cinema','kodak_2383'),
 ('kodak_verita_200d','Verita 200D','Cinema',200,'Gentle contrast, natural skin','kodak_2383'),
 ('kodak_vision3_200t','Vision3 200T','Cinema',200,'Tungsten cinema, clean and rich','kodak_2383'),
 ('kodak_vision3_500t','Vision3 500T','Cinema',500,'Night interiors, long soft highlights','kodak_2383'),
 ('kodak_vision3_500t*','500T, no remjet','Cinema',800,'Red glow around lights, CineStill style','kodak_2383'),
 ('trix_400','Tri-X 400','Black and white',400,'Gritty reportage','mg3'),
 ('hp5_plus','HP5 Plus','Black and white',400,'Even, open shadows','mg3'),
 ('fp4_plus','FP4 Plus','Black and white',125,'Smooth and detailed','mg3'),
 ('tmax_100','T-Max 100','Black and white',100,'Very fine, modern tones','mg3'),
 ('delta_3200','Delta 3200','Black and white',3200,'Big, beautiful grain','mg3'),
 ('tmax_p3200','T-Max P3200','Black and white',3200,'Dark rooms, loud grain','mg3'),
]
SPEC = dict(trix_400='D1_0_above_fog', tmax_100='D1_0_above_dmin', tmax_p3200='D1_0_above_dmin', hp5_plus='wedge_spectrogram', fp4_plus='wedge_spectrogram', delta_3200='wedge_spectrogram')
PAPERS = [('kodak_portra_endura','Portra Endura','Softest'),('kodak_supra_endura','Supra Endura','Balanced'),('kodak_endura_premier','Endura Premier','Deep, modern'),
 ('kodak_ultra_endura','Ultra Endura','Punchy'),('kodak_ektacolor_edge','Ektacolor Edge','Minilab'),('fujifilm_crystal_archive_typeii','Crystal Archive','Fuji minilab'),
 ('kodak_2383','2383 cinema print','Projected film'),('kodak_2393','2393 cinema print','Deeper blacks')]
NAMES = dict(w8='Yellow', w21='Orange', w25='Red', w58='Green', w81a='Warm', w82a='Cool', w85='85')
films, papers = [], []
for id, name, fam, iso, note, paper in FILMS:
    src = id.rstrip('*'); d = silver(src, SPEC[src], 'wedge' in SPEC[src]) if src in SPEC else colour(src)
    g = G[id]; films.append(dict(id=id.replace('*', '_noremjet'), name=name, family=fam, iso=iso, note=note, paper=paper, rms=r5(g['rms']), cloud=g['cloud'], halo=r5(g['halo']), halo_um=g['halo_um'], soft=g['soft'], **d, **pushes(src, d)))
for id, name, note in PAPERS: papers.append(dict(id=id, name=name, note=note, **colour(id)))
for g in ('00', '0', '1', '2', '3', '4', '5'): papers.append(dict(id='mg' + g, name='Multigrade ' + g, note='Ilford, grade ' + g, **multigrade(g)))
papers.append(dict(id='mgsplit', name='Split grade', note='Soft and hard', **multigrade('3')) | dict(shift=r5([half('5') - half('00')])[0])) # the app mixes its curve from 00 and 5
filters = [dict(id=f['id'], name=NAMES[f['id']], mono=f['id'] not in ('w81a', 'w82a', 'w85'), t=r5(f['t'])) for i in NAMES for f in P['filters'] if f['id'] == i]
out = dict(filters=filters, cmf=r5(np.array(B['cmf']).T), primaries=r5(B['primaries']), d55=r5(B['ill']['D55']), tungsten=r5(B['ill']['T']), d50=r5(B['ill']['D50']), projector=r5(B['ill']['K75P']), enlarger=r5(B['ill']['enlarger']), films=films, papers=papers)
json.dump(out, open('resources/films.json', 'w'), separators=(',', ':'))
print(len(films), 'films', len(papers), 'papers', len(filters), 'filters', {f['id']: f.get('dev') for f in films if f.get('dev')})
