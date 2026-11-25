// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_grove_placement;

import christmas_grove : FestiveGroveModel,GroveLayout,GroveStyle,groveFamily,giftPositions;
import christmas_decorations : FestivePart;
import dlib.math;
import dlib.math.portable;
import sacmap : ZeroDisplacement;
import sacobject : SacObject;
import state : ObjectState;
import std.algorithm : min,max;
import std.math : isFinite;
import util : facingQuaternion;

// One persistent local site per complete altar. Only render geometry is owned
// here; no objects, IDs, map records, collision shapes or commands are created.
class FestiveGroveSite(B) {
    FestiveGroveModel!B model;
    Vector3f origin;
    bool placed;
    private Object map;
    private int parentId;
    private char[4] previousTag;
    private Vector2f parentXY;
    private FestivePart!B[] previousParts;
    private float floor;

    private struct Bounds { float radius=0; float low,high; bool valid; }
    private struct Obstacle { Vector3f position; Bounds bounds; float scale; }
    private static Bounds[SacObject!B] cachedBounds;

    private static Bounds bounds(SacObject!B object) {
        if(auto found=object in cachedBounds) return *found;
        Bounds result; result.low=float.infinity; result.high=-float.infinity;
        foreach(i,mesh;object.meshes[0]) {
            auto material=object.materials[i];
            if(!material) continue;
            auto blend=B.blending(material);
            if(blend==B.Blending.Transparent || blend==B.Blending.Additive) continue;
            foreach(face;mesh.indices) foreach(index;face) {
                auto p=mesh.vertices[index];
                result.radius=max(result.radius,p.xy.length);
                result.low=min(result.low,p.z); result.high=max(result.high,p.z);
            }
        }
        result.valid=isFinite(result.radius) && isFinite(result.high) && result.high-result.low>1.0f && result.radius<180;
        cachedBounds[object]=result;
        return result;
    }

    private bool sameLayout(ObjectState!B world,int id,char[4] tag,Vector3f parent,scope FestivePart!B[] parts) {
        if(map !is world.map || parentId!=id || previousTag!=tag || parentXY!=parent.xy || previousParts.length!=parts.length) return false;
        foreach(i,p;parts) {
            auto old=previousParts[i];
            // Vertical terrain animation moves the source altar and the site,
            // while the horizontal supporting footprint remains the same.
            if(old.object !is p.object || old.offset.xy!=p.offset.xy || old.rotation!=p.rotation || old.scale!=p.scale) return false;
        }
        return true;
    }

    bool prepare(ObjectState!B world,int id,char[4] tag,Vector3f parent,scope FestivePart!B[] parts) {
        if(!sameLayout(world,id,tag,parent,parts)) {
            map=world.map; parentId=id; previousTag=tag; parentXY=parent.xy; previousParts=parts.dup;
            placed=plan(world,id,tag,parent,parts);
        }
        if(!placed || !world.map.isOnGround(origin)) return false;
        // Match the native static scenery's height response to terrain spells.
        // Direct map sampling avoids applying or modifying simulation edges.
        origin.z=world.map.getGroundHeight(origin,ObjectState!B.Displacement(world))+.015f;
        return isFinite(origin.z);
    }

    bool explored(ObjectState!B world,int renderSide,int owner) {
        if(!placed) return false;
        if(!world.fogOfWar3d || owner==renderSide) return true;
        if(!world.positionExploredBySide(renderSide,origin)) return false;
        // A newly added tree must not reveal an unexplored strip outside the
        // altar's known footprint. Require the crown's surrounding ground too.
        foreach(i;0..8) {
            float a=2*pi!float*i/8;
            if(!world.positionExploredBySide(renderSide,origin+Vector3f(cos(a),sin(a),0)*model.radius)) return false;
        }
        return true;
    }

    private bool plan(ObjectState!B world,int id,char[4] tag,Vector3f parent,scope FestivePart!B[] parts) {
        float altarRadius=0;
        Vector2f[] pillars;
        foreach(p;parts) {
            foreach(mesh;p.object.meshes[0]) foreach(v;mesh.vertices)
                altarRadius=max(altarRadius,p.point(v).xy.length);
            if(!p.object.isAltar && !p.object.isAltarRing && p.offset.xy.lengthsqr>4)
                pillars~=p.offset.xy.normalized();
        }
        if(!isFinite(altarRadius) || altarRadius<1) return false;
        Obstacle[] obstacles;
        foreach(ref objects;world.obj.opaqueObjects.staticObjects.data) {
            if(!objects.length || objects.sacObject.isSaxs) continue;
            auto shape=bounds(objects.sacObject);
            if(!shape.valid) continue;
            foreach(j;0..objects.length) {
                if(objects.buildingIds[j]==id || objects.scales[j]<=0) continue;
                obstacles~=Obstacle(objects.positions[j],shape,objects.scales[j]);
            }
        }
        int family=groveFamily(tag);
        Vector3f chosen=Vector3f.init;
        GroveLayout layout;
        float treeRadius=family==2?9.68f:10.2f;
        foreach(scale;[1.0f,.84f,.70f]) {
            float best=float.infinity;
            foreach(ring;0..3) foreach(i;0..16) {
                float angle=-pi!float*.25f+i*pi!float/8;
                auto radial=Vector2f(cos(angle),sin(angle));
                float radius=altarRadius+treeRadius*scale+4+ring*6;
                auto point=parent+Vector3f(radial.x*radius,radial.y*radius,0);
                if(!world.map.isOnGround(point)) continue;
                float low=float.infinity,high=-float.infinity;
                bool suitable=true;
                foreach(r;[0.0f,3.5f,8.0f]) foreach(j;0..16) {
                    float a=2*pi!float*j/16;
                    auto q=point+Vector3f(cos(a),sin(a),0)*r*scale;
                    if(!world.map.isOnGround(q)) { suitable=false; break; }
                    float z=world.map.getGroundHeight(q,ZeroDisplacement());
                    if(!isFinite(z)) { suitable=false; break; }
                    low=min(low,z); high=max(high,z);
                }
                if(!suitable || high-low>2.4f*scale) continue;
                point.z=world.map.getGroundHeight(point,ZeroDisplacement());
                foreach(obstacle;obstacles) {
                    auto s=obstacle.scale;
                    if(obstacle.position.z+obstacle.bounds.high*s<point.z+.7f ||
                        obstacle.position.z+obstacle.bounds.low*s>point.z+31*scale) continue;
                    float clearance=treeRadius*scale+obstacle.bounds.radius*s+1.0f;
                    if((point.xy-obstacle.position.xy).lengthsqr<clearance*clearance) { suitable=false; break; }
                }
                if(!suitable) continue;
                float alignment=-1;
                foreach(pillar;pillars) alignment=max(alignment,dot(pillar,radial));
                float score=4*(high-low)+ring*2.4f+i*.025f+3*(1-alignment);
                if(score<best) { best=score; chosen=point; layout.scale=scale; }
            }
            if(isFinite(best)) break;
        }
        if(isNaN(chosen.x)) return false;
        origin=chosen; floor=chosen.z;
        auto toward=(parent.xy-origin.xy).normalized();
        layout.facing=atan2(toward.x,-toward.y);
        auto rotation=facingQuaternion(layout.facing);
        foreach(i;0..8) {
            float a=2*pi!float*i/8;
            auto p=origin+rotation.rotate(Vector3f(cos(a)*3.5f,sin(a)*3.5f,0)*layout.scale);
            layout.roots[i]=(world.map.getGroundHeight(p,ZeroDisplacement())-floor)/layout.scale;
        }
        int visibleGifts;
        auto positions=giftPositions();
        foreach(i,p0;positions) {
            auto p=origin+rotation.rotate(p0*layout.scale);
            float low=float.infinity,high=-float.infinity;
            bool suitable=world.map.isOnGround(p);
            foreach(x;[-1.7f,1.7f]) foreach(y;[-1.2f,1.2f]) {
                auto q=p+rotation.rotate(Vector3f(x,y,0)*layout.scale);
                if(!world.map.isOnGround(q)) { suitable=false; continue; }
                auto z=world.map.getGroundHeight(q,ZeroDisplacement());
                low=min(low,z); high=max(high,z);
            }
            layout.giftVisible[i]=suitable && isFinite(low) && high-low<.95f*layout.scale;
            if(layout.giftVisible[i]) { layout.gifts[i]=(low-floor)/layout.scale; ++visibleGifts; }
        }
        if(visibleGifts<4) return false;
        if(!model) model=new FestiveGroveModel!B(family,GroveStyle.lanterns,layout);
        else model.build(family,GroveStyle.lanterns,layout);
        return true;
    }
}
