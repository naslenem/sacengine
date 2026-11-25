// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_lights;

import christmas_decorations;
import christmas_grove : GroveRenderers;
import christmas_grove_placement : FestiveGroveSite;
import dagon.graphics.light : LightSource;
import dlib.image.color : Color4f;
import dlib.math;
import dlib.math.portable;
import renderer : RenderInfo;
import sacobject : SacObject,RenderMode;
import state : ObjectState,staticObjectReadById;
import std.algorithm : min,max,clamp,sort;
import util : Array;

// Only the local renderer owns these assemblies. Native building IDs are read
// for placement; no extra entities, commands, assets or RNG enter the world.
struct ChristmasLights(B) {
    float cozy=1;
    private enum maxPointLights=24;
    // Keep trees and presents paused until placement and unit visibility are
    // addressed. Set true to restore the existing grove implementation.
    private enum enableGroves=false;
    private struct Entry {
        int id,index,slot=-1;
        Vector3f origin;
        float distance;
    }
    private struct Slot {
        int id;
        bool used,complete;
        Array!(FestivePart!B) parts;
        FestiveDecorationModel!B model;
        FestiveGroveSite!B grove;
        bool groveVisible;
    }
    private struct Candidate {
        Vector3f position;
        Vector3f tint;
        int color;
        float energy,radius,score;
        bool groundLamp;
        int owner;
    }
    private Array!Slot slots;
    private Array!Entry visible;
    private Array!Candidate candidates,selected;
    private DecorationRenderer!B renderer;
    private GroveRenderers!B groves;
    private LightSource[maxPointLights] illumination;
    private Object map;

    private void collect(ObjectState!B world,ref RenderInfo!B info) {
        if(map !is world.map) {
            map=world.map;
            foreach(ref slot;slots.data) slot.id=0;
        }
        visible.length=0;
        auto buildings=&world.obj.opaqueObjects.buildings;
        foreach(i;0..buildings.length) {
            ref building=(*buildings)[i];
            bool altar=building.sacBuilding.isAltar;
            if(!altar && !building.sacBuilding.isManalith) continue;
            if(!altar && building.health<=0) continue;
            if(!building.componentIds.length || building.componentIds[0]<=0) continue;
            auto origin=world.staticObjectReadById!((ref objects,int j)=>objects.positions[j],()=>Vector3f.init)(building.componentIds[0]);
            if(isNaN(origin.x)) continue;
            float distance=(origin-info.camera.position).lengthsqr;
            if(world.fogOfWar3d && building.side!=info.renderSide && !world.positionExploredBySide(info.renderSide,origin)) continue;
            visible~=Entry(building.id,i,-1,origin,distance);
        }
        visible.data.sort!"a.distance < b.distance";
        // Decorations use the same view clipping as native building meshes.
        // Grow the reusable cache rather than dropping distant structures or
        // replacing a visible altar when more manaliths enter the nearest set.
        if(slots.length<visible.length) slots.length=visible.length;
        foreach(ref slot;slots.data) { slot.used=false; slot.complete=false; slot.groveVisible=false; }
        // Reserve existing slots before reusing a free one, avoiding cache
        // churn when the distance order changes while the camera moves.
        foreach(ref entry;visible.data) foreach(i,ref slot;slots.data)
            if(slot.id==entry.id) { entry.slot=cast(int)i; slot.used=true; break; }
        foreach(ref entry;visible.data) {
            if(entry.slot<0) foreach(i,ref slot;slots.data) if(!slot.used) {
                entry.slot=cast(int)i; slot.used=true; slot.id=entry.id; break;
            }
            ref slot=slots[entry.slot];
            slot.parts.length=0;
            ref building=(*buildings)[entry.index];
            bool complete=true;
            foreach(id;building.componentIds.data) {
                if(id<=0) { complete=false; continue; }
                world.staticObjectReadById!((ref objects,int j) {
                    static if(typeof(objects).renderMode==RenderMode.opaque) {
                        auto p=objects.positions[j];
                        if(world.fogOfWar3d && building.side!=info.renderSide && !world.positionExploredBySide(info.renderSide,p)) {
                            complete=false; return;
                        }
                        slot.parts~=FestivePart!B(objects.sacObject,p-entry.origin,objects.rotations[j],objects.scales[j]);
                    } else complete=false;
                },(){ complete=false; })(id);
            }
            // Spanning garlands require every supporting component to exist.
            // Half-built or partially hidden altars never leave floating bays.
            if(!complete || slot.parts.length!=building.componentIds.length) continue;
            if(!slot.model) slot.model=new FestiveDecorationModel!B;
            slot.model.rebuild(slot.parts.data,building.sacBuilding.isAltar,building.sacBuilding.components[0].tag);
            slot.complete=true;
            static if(enableGroves) if(building.sacBuilding.isAltar) {
                if(!slot.grove) slot.grove=new FestiveGroveSite!B;
                if(slot.grove.prepare(world,entry.id,building.sacBuilding.components[0].tag,entry.origin,slot.parts.data))
                    slot.groveVisible=slot.grove.explored(world,info.renderSide,building.side);
            }
        }
    }

    void hide() {
        visible.length=0; candidates.length=0; selected.length=0;
        foreach(light;illumination) if(light) { light.energy=0; light.radius=0; light.position=Vector3f(-1000000,-1000000,-1000000); }
    }

    // A spatially separated pool illuminates several pillars/eaves instead of
    // spending the entire budget on the closest cluster of tiny bulbs.
    void update(ObjectState!B world,ref RenderInfo!B info,float seconds) {
        collect(world,info); candidates.length=0; selected.length=0;
        auto palette=decorationPalette();
        void offerLight(Vector3f p,int color,Color4f tint,float energy,float radius,int owner=0,float height=1000) {
            if(energy<=0) return;
            float distance=(p-info.camera.position).lengthsqr;
            if(distance>85.0f^^2) return;
            Candidate c;
            c.position=p; c.tint=tint.rgb; c.color=color; c.energy=energy; c.radius=radius;
            c.owner=owner;
            c.groundLamp=cozy>0 && (color==0 || color==3) && height>=-.5f && height<9;
            if(c.groundLamp) {
                c.radius=radius*(1+.80f*cozy);
                c.energy=energy*(1+.45f*cozy);
                float tintAmount=min(.70f,.55f*cozy);
                c.tint=c.tint*(1-tintAmount)+Vector3f(1,.76f,.43f)*tintAmount;
            }
            c.score=distance/(.8f+1.5f*energy);
            if(c.groundLamp)c.score*=.28f;
            candidates~=c;
        }
        foreach(ref entry;visible.data) {
            ref slot=slots[entry.slot];
            if(!slot.complete) continue;
            foreach(bulb;slot.model.bulbs.data) {
                auto p=entry.origin+bulb.position;
                offerLight(p,bulb.color,palette[bulb.color==3?9:2+bulb.color],bulb.energy,bulb.radius,entry.id,p.z-entry.origin.z);
            }
            if(slot.groveVisible) foreach(bulb;slot.grove.model.bulbs.data)
                offerLight(slot.grove.origin+bulb.position,bulb.color,slot.grove.model.lightColor(bulb.color),bulb.energy,bulb.radius);
        }
        candidates.data.sort!"a.score < b.score";
        int groundLamps=0;
        foreach(candidate;candidates.data) {
            bool crowded;
            int perBuilding=0;
            foreach(other;selected.data) {
                if(candidate.groundLamp && other.groundLamp && candidate.owner==other.owner)++perBuilding;
                if((candidate.position-other.position).lengthsqr<3.8f^^2 ||
                    (candidate.groundLamp && other.groundLamp && (candidate.position.xy-other.position.xy).lengthsqr<7.0f^^2)) {crowded=true;break;}
            }
            if(candidate.groundLamp && (groundLamps>=8 || perBuilding>=4))continue;
            if(crowded) continue;
            selected~=candidate;
            if(candidate.groundLamp)++groundLamps;
            if(selected.length==maxPointLights) break;
        }
        foreach(i,ref light;illumination) {
            if(i>=selected.length) {
                if(light) { light.energy=0; light.radius=0; light.position=Vector3f(-1000000,-1000000,-1000000); }
                continue;
            }
            if(!light) light=B.scene.lightManager.addLight(Vector3f(0,0,0),Color4f(1,1,1,1),0,0,.20f);
            auto candidate=selected[i];
            light.position=candidate.position;
            light.color=candidate.tint;
            light.radius=clamp(candidate.radius,3.0f,6.0f);
            light.energy=1.4f*min(candidate.groundLamp?3.2f:1.8f,candidate.energy)*(.95f+.05f*sin(seconds*.55f+candidate.color));
        }
    }

    float[16] snowLanterns() {
        float[16] values=0;
        int count=0;
        foreach(light;selected.data) if(light.groundLamp) {
            foreach(axis;0..3)values[count*4+axis]=light.position[axis];
            values[count*4+3]=clamp(light.radius,6.8f,10.5f);
            if(++count==4)break;
        }
        return values;
    }
    size_t activeLightCount(){return selected.length;}
    size_t groundLightCount(){size_t count=0;foreach(light;selected.data)if(light.groundLamp)++count;return count;}

    void drawShadow(ObjectState!B world,ref RenderInfo!B info,B.RenderContext rc,float seconds) {
        if(!rc.shadowMode) return;
        collect(world,info);
        foreach(ref entry;visible.data) {
            ref slot=slots[entry.slot];
            if(slot.complete && slot.groveVisible) groves.draw(slot.grove.model,slot.grove.origin,rc,seconds);
        }
    }

    void drawOpaque(ObjectState!B world,ref RenderInfo!B info,B.RenderContext rc,float seconds) {
        if(rc.shadowMode) return;
        collect(world,info);
        foreach(ref entry;visible.data) {
            auto slot=&slots[entry.slot];
            if(slot.complete) renderer.draw(slot.model,entry.origin,rc,seconds);
            if(slot.complete && slot.groveVisible) groves.draw(slot.grove.model,slot.grove.origin,rc,seconds);
        }
    }
    void drawGlow(ObjectState!B world,ref RenderInfo!B info,B.RenderContext rc,float seconds) {
        if(rc.shadowMode) return;
        collect(world,info);
        foreach(ref entry;visible.data) {
            auto slot=&slots[entry.slot];
            if(slot.complete) renderer.drawGlow(slot.model,entry.origin,rc,seconds);
            if(slot.complete && slot.groveVisible) groves.drawGlow(slot.grove.model,slot.grove.origin,rc,seconds);
        }
    }
}
