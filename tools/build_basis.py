# Tables for the engine: CIE observer, illuminants, and three non-negative reflectance primaries for linear sRGB.
import numpy as np, colour, json, warnings; warnings.filterwarnings('ignore')
from scipy.optimize import minimize, LinearConstraint, Bounds
wl=np.arange(380,781,10.); sh=colour.SpectralShape(380,780,10)
cmf=colour.MSDS_CMFS['CIE 1931 2 Degree Standard Observer'].copy().align(sh).values
def sd(n): return colour.SDS_ILLUMINANTS[n].copy().align(sh).values
D65=sd('D65'); A=np.array([[.4123908,.35758434,.18048079],[.21263901,.71516868,.07219232],[.01933082,.11919478,.95053215]])
W=(cmf*D65[:,None]).T; W/=W[1].sum()           # refl -> XYZ
n=len(wl); T=np.linalg.solve(A,W)              # refl -> linear sRGB
T/=T.sum(1,keepdims=True)
D=np.diff(np.eye(n),axis=0)
Q=np.kron(np.eye(3),D.T@D)
Aeq=[];lo=[]
for p in range(3):
    for c in range(3):
        r=np.zeros(3*n); r[p*n:(p+1)*n]=T[c]; Aeq.append(r); lo.append(1.0*(p==c))
for i in range(n):
    r=np.zeros(3*n); r[[i,n+i,2*n+i]]=1; Aeq.append(r); lo.append(1.)
Aeq=np.array(Aeq); lo=np.array(lo)
tol=np.concatenate([np.full(9,2e-3),np.zeros(n)])
x0=np.concatenate([(wl>590)*1.,((wl>490)&(wl<=590))*1.,(wl<=490)*1.])
r=minimize(lambda x:.5*x@Q@x,x0,jac=lambda x:Q@x,hess=lambda x:Q,method='trust-constr',constraints=LinearConstraint(Aeq,lo-tol,lo+tol),bounds=Bounds(0,1),options=dict(maxiter=3000,gtol=1e-7))
P=r.x.reshape(3,n); print('constraint err',np.abs(T@P.T-np.eye(3)).max(),'sum err',np.abs(P.sum(0)-1).max(),P.min(),P.max(), r.status)
def bb(t): return (wl*1e-9)**-5/(np.exp(1.4388e-2/(wl*1e-9*t))-1)
ill={k:sd(k) for k in('D55','D50','D65')}; ill['T']=bb(3200); ill['enlarger']=bb(3200); ill['K75P']=bb(5400)
json.dump(dict(wl=wl.tolist(),cmf=cmf.tolist(),primaries=P.tolist(),ill={k:(v/v[np.argmin(abs(wl-560))]).tolist() for k,v in ill.items()}),open('basis.json','w'))
