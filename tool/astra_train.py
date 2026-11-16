"""Experimental episodic policy-gradient trainer for ASTRA recovery actions.

Requires independent reference trajectories; recordings alone are not labels.
Manifest: [{"walk":"walk.jsonl", "reference":"reference.csv", "split":"train"}, ...]
Reference columns: time_s,x,y,sigma_m, in map metres and the recording's clock.
Use whole-walk train/validation splits. CLI paths in a manifest are relative to it.

This produces a RESEARCH CANDIDATE. It does not install a policy, claim a
calibrated posterior, or certify doorway/region accuracy from point error alone.
"""
import argparse
import bisect
import csv
import json
import math
import random
from pathlib import Path
from astra_replay import NativeEngine

ACTIONS = [15.0, 30.0, 45.0]

def probabilities(weights, features):
    logits = [sum(w*x for w,x in zip(row,features)) for row in weights]
    exps = [math.exp(v-max(logits)) for v in logits]
    return [v/sum(exps) for v in exps]

def load_episode(item, base):
    with (base/item['walk']).open(encoding='utf-8') as stream:
        events = [json.loads(line) for line in stream]
    with (base/item['reference']).open(encoding='utf-8') as stream:
        refs = sorted((float(r['time_s']),float(r['x']),float(r['y']),float(r['sigma_m']))
                      for r in csv.DictReader(stream))
    if not events or events[0]['kind'] != 'config' or len(refs)<5:
        raise ValueError('Each walk needs a configuration and at least five independent references')
    if any(not all(math.isfinite(v) for v in r) or not 0<r[3]<=.5 for r in refs):
        raise ValueError('Reference uncertainty must be documented and between 0 and 0.5 m')
    return events, refs

def episode(library, data, weights, rng=None):
    events,refs=data
    engine=NativeEngine(library,events[0]['values'])
    decisions=[]; outputs=[]; next_action=-math.inf
    current=engine.event(9,[])
    try:
        for event in events[1:]:
            kind=int(event['kind']); values=event['values']
            if kind==0:
                t=values[0]
                if t>=next_action:
                    features=[1.0,min(current[4]/5,1),current[3],float(current[11]==2)]
                    probs=probabilities(weights,features)
                    action=rng.choices(range(3),weights=probs)[0] if rng else max(range(3),key=probs.__getitem__)
                    engine.event(6,[ACTIONS[action]])
                    decisions.append((features,probs,action))
                    next_action=t+1
                current=engine.event(kind,values)
                outputs.append((t,current.copy()))
            else:
                current=engine.event(kind,values)
        times=[t for t,_ in outputs]
        errors=[]; uncertain=[]
        for t,x,y,sigma in refs:
            i=bisect.bisect_right(times,t)-1
            if i>=0 and t-times[i]<=.25:
                out=outputs[i][1]
                errors.append(min(20.0,math.hypot(out[0]-x,out[1]-y)))
                uncertain.append(out[3])
        if len(errors)<5:
            raise ValueError('Reference times do not overlap enough causal motion outputs')
        # Episodic return penalizes error and complete abstention. Point error is
        # insufficient for deployment: door correctness needs separate labels.
        loss=sum(errors)/len(errors)+.1*sum(uncertain)/len(uncertain)
        return loss,decisions
    finally:
        engine.close()

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('manifest'); parser.add_argument('--library',required=True)
    parser.add_argument('--output',required=True); parser.add_argument('--epochs',type=int,default=30)
    args=parser.parse_args()
    manifest=Path(args.manifest).resolve()
    items=json.loads(manifest.read_text(encoding='utf-8'))
    identifiers=[str((manifest.parent/i['walk']).resolve()) for i in items]
    if len(set(identifiers))!=len(identifiers):
        raise ValueError('A walk cannot appear in both training and validation')
    train=[load_episode(i,manifest.parent) for i in items if i['split']=='train']
    validation=[load_episode(i,manifest.parent) for i in items if i['split']=='validation']
    if len(train)<3 or len(validation)<2:
        raise ValueError('At least three training and two separate validation walks are required')
    weights=[[0.0]*4 for _ in ACTIONS]; weights[1][0]=.1
    baseline=[[0.0]*4 for _ in ACTIONS]; baseline[1][0]=1
    rng=random.Random(7641); running_return=0.0; initialized=False
    for _ in range(max(1,args.epochs)):
        order=list(train); rng.shuffle(order)
        for data in order:
            loss,decisions=episode(args.library,data,weights,rng)
            reward=-loss
            if not initialized:
                running_return=reward; initialized=True
            advantage=max(-5,min(5,reward-running_return))
            running_return=.9*running_return+.1*reward
            for features,probs,action in decisions:
                for a in range(3):
                    for j in range(4):
                        gradient=((1 if a==action else 0)-probs[a])*features[j]
                        weights[a][j]+= .01*advantage*gradient/max(1,len(decisions))
                        weights[a][j]=max(-3,min(3,weights[a][j]))
    comparisons=[]
    for data in validation:
        old,_=episode(args.library,data,baseline)
        new,_=episode(args.library,data,weights)
        comparisons.append({'standard_loss':old,'candidate_loss':new})
    result={'schema':1,'engine':'ASTRA','algorithm':'episodic REINFORCE',
            'features':['bias','spread_div_5','uncertain','gps_active'],
            'actions_degrees':ACTIONS,'weights':weights,'validation':comparisons,
            'deployable':False,'status':'Research candidate; independent door/region and device validation required'}
    Path(args.output).write_text(json.dumps(result,indent=2),encoding='utf-8')
    print(result['status'])

if __name__=='__main__':
    main()
