// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_drifts;

import derelict.opengl;
import dlib.core.memory : New, Delete;
import dlib.image.color : Color4f;
import dlib.math;
import dlib.math.portable;
import renderer : RenderInfo;
import sacmap : SacMap, ZeroDisplacement;
import sacobject : SacObject;
import state : ObjectState, StaticObjectFlags, buildingById;
import std.algorithm : clamp, min, max, sort;
import std.math : pow;
import util : Array, makeOnePixelImage;
import christmas_wind : snowWindX,snowWindY;

// Cosmetic terrain meshes. They share the terrain's GPU displacement, while
// simulation heights, collisions, navigation and picking remain unchanged.
struct ChristmasDrifts(B) {
    private enum segments=20, rings=5;
    private enum verticesPerPatch=1+segments*rings;
    private enum facesPerPatch=segments*(2*rings-1);
    private B.TerrainMesh mesh;
    private B.Material surface;
    private B.Texture white, snow;
    private SacMap!B map;
    private int lastFrame=int.min, capacity;
    private uint builtSignature, builtEdges;
    private int numVertices, numFaces, patches;

    private struct Footprint { Vector2f low, high; bool suitable; }
    private Footprint[SacObject!B] footprints;
    private struct Anchor {
        Vector3f position;
        Quaternionf rotation;
        float scale;
        Footprint footprint;
        int id;
    }
    private Array!Anchor anchors;

    @property int count() const { return patches; }

    private Footprint footprint(SacObject!B object) {
        if (auto cached=object in footprints) return *cached;
        Footprint result;
        float lowZ=float.infinity, highZ=-float.infinity;
        foreach (part;object.meshes[0]) foreach (v;part.vertices) {
            lowZ=min(lowZ,v.z); highZ=max(highZ,v.z);
        }
        result.low=Vector2f(float.infinity,float.infinity);
        result.high=-result.low;
        // Sample the foot of the mesh, not its often much wider canopy.
        auto cutoff=max(0.65f,lowZ+1.25f);
        foreach (part;object.meshes[0]) foreach (v;part.vertices) if(v.z<=cutoff) {
            result.low.x=min(result.low.x,v.x); result.low.y=min(result.low.y,v.y);
            result.high.x=max(result.high.x,v.x); result.high.y=max(result.high.y,v.y);
        }
        auto extent=result.high-result.low;
        result.suitable=highZ>1.4f && highZ-lowZ>2.0f &&
            extent.x>0.6f && extent.y>0.6f && extent.x<30 && extent.y<30;
        footprints[object]=result;
        return result;
    }

    private static float variation(uint seed) {
        seed^=seed>>16; seed*=0x7feb352du; seed^=seed>>15;
        seed*=0x846ca68bu; seed^=seed>>16;
        return (seed & 0xffff)/65535.0f;
    }

    private static void resize(T)(ref T[] values,size_t count) {
        if(values.length) Delete(values);
        values=New!(T[])(count);
    }

    private bool allocate(int required) {
        if(mesh && capacity>=required) return false;
        if(!mesh) mesh=B.makeTerrainMesh(0,0);
        capacity=max(required,max(32,capacity*2));
        resize(mesh.vertices,capacity*verticesPerPatch);
        resize(mesh.normals,capacity*verticesPerPatch);
        resize(mesh.texcoords,capacity*verticesPerPatch);
        resize(mesh.coords,capacity*verticesPerPatch);
        resize(mesh.indices,capacity*facesPerPatch);
        mesh.vertices[]=Vector3f(0,0,0);
        mesh.normals[]=Vector3f(0,0,1);
        mesh.texcoords[]=Vector2f(0,0);
        mesh.coords[]=Vector2f(0,0);
        mesh.indices[]=[0u,0u,0u];
        if(!surface) {
            white=B.makeTexture(makeOnePixelImage(Color4f(1,1,1,1)));
            snow=B.makeTexture(makeOnePixelImage(Color4f(0.80f,0.87f,0.93f,1)));
            surface=B.makeMaterial(B.terrainMaterialBackend);
            surface.roughness=0.96f;
            surface.metallic=0.0f;
            surface.energy=0.0f;
            surface.detailFactor=0.0f;
            surface.setInput("winterDrift",1);
        }
        return true;
    }

    private bool addPatch(ObjectState!B world,Vector3f center,Vector2f across,
        float radius,float width,float height,uint seed) {
        if(patches==capacity || !world.map.isOnGround(center)) return false;
        auto start=numVertices, firstFace=numFaces;
        auto tangent=Vector2f(-across.y,across.x);
        float lowZ=float.infinity,highZ=-float.infinity;
        foreach(v;0..verticesPerPatch) {
            float r=0,angle=0;
            if(v) { r=float((v-1)/segments+1)/rings; angle=2*pi!float*((v-1)%segments)/segments; }
            float phase=6.28f*variation(seed);
            float edge=1.0f+0.08f*sin(3*angle+phase)+0.045f*cos(5*angle-phase);
            auto offset=r*edge*(radius*cos(angle)*across+width*sin(angle)*tangent);
            auto p=center+Vector3f(offset.x,offset.y,0);
            if(!world.map.isOnGround(p)) { numVertices=start; numFaces=firstFace; return false; }
            float ground=world.map.getGroundHeight(p,ZeroDisplacement());
            lowZ=min(lowZ,ground); highZ=max(highZ,ground);
            // Bury the smooth outer rim slightly in the original surface.
            float profile=pow(max(0.0f,1-r*r),1.35f);
            float asymmetry=1.0f+0.12f*r*cos(angle+6.28f*variation(seed));
            p.z=ground+height*profile*asymmetry-0.035f;
            mesh.vertices[numVertices]=p;
            mesh.coords[numVertices]=Vector2f(p.x,p.y)/2560.0f;
            mesh.texcoords[numVertices]=Vector2f(0.5f+0.5f*r*cos(angle),0.5f+0.5f*r*sin(angle));
            mesh.normals[numVertices++]=Vector3f(0,0,0);
        }
        // Banks should not bridge cliffs, missing terrain or steep rock faces.
        if(highZ-lowZ>max(radius,width)*0.85f) {
            numVertices=start; numFaces=firstFace; return false;
        }
        void face(int a,int b,int c) { mesh.indices[numFaces++]=[cast(uint)a,cast(uint)b,cast(uint)c]; }
        foreach(j;0..segments) face(start,start+1+j,start+1+(j+1)%segments);
        foreach(r;0..rings-1) foreach(j;0..segments) {
            int a=start+1+r*segments+j,b=start+1+r*segments+(j+1)%segments;
            face(a,a+segments,b+segments); face(a,b+segments,b);
        }
        foreach(triangle;mesh.indices[firstFace..numFaces]) {
            auto normal=cross(mesh.vertices[triangle[1]]-mesh.vertices[triangle[0]],
                mesh.vertices[triangle[2]]-mesh.vertices[triangle[0]]);
            foreach(index;triangle) mesh.normals[index]+=normal;
        }
        foreach(ref normal;mesh.normals[start..numVertices])
            normal=normal.lengthsqr>0.000001f?normal.normalized():Vector3f(0,0,1);
        ++patches;
        return true;
    }

    private void prepare(ObjectState!B world,ref RenderInfo!B info) {
        if(map is world.map && lastFrame==world.frame) return;
        lastFrame=world.frame;
        anchors.length=0;
        uint signature=2166136261u;
        foreach(ref objects;world.obj.opaqueObjects.staticObjects.data) {
            if(!objects.length || objects.sacObject.isSaxs) continue;
            auto foot=footprint(objects.sacObject);
            if(!foot.suitable) continue;
            foreach(j;0..objects.length) {
                if(objects.flagss[j]&StaticObjectFlags.hovering) continue;
                auto position=objects.positions[j];
                if(world.fogOfWar3d && !world.positionExploredBySide(info.renderSide,position)) {
                    int side=world.buildingById!((ref building)=>building.side,()=>-1)(objects.buildingIds[j]);
                    if(side!=info.renderSide) continue;
                }
                if(!world.map.isOnGround(position)) continue;
                auto rotation=objects.rotations[j];
                anchors~=Anchor(position,rotation,objects.scales[j],foot,objects.ids[j]);
                signature=(signature^cast(uint)objects.ids[j])*16777619u;
                // Base geometry uses ZeroDisplacement; the shader already follows
                // Eruption/Quake. Vertical motion must not rebuild every bank.
                foreach(component;[position.x,position.y,rotation.x,rotation.y,rotation.z,rotation.w,objects.scales[j]])
                    signature=(signature^cast(uint)(cast(int)(component*10000)))*16777619u;
            }
        }
        auto edges=world.obj.opaqueObjects.edgeChanges.hash;
        bool changed=map !is world.map || builtSignature!=signature || builtEdges!=edges;
        if(!changed) return;
        // Stable placement over the whole explored map: moving the camera
        // cannot replace banks with a different nearest-object set.
        bool resized=allocate(cast(int)anchors.length*3);
        map=world.map;
        builtSignature=signature; builtEdges=edges;
        anchors.data.sort!"a.id < b.id";
        patches=numVertices=numFaces=0;
        foreach(ref anchor;anchors.data) {
            auto span=(anchor.footprint.high-anchor.footprint.low)*0.5f*anchor.scale;
            auto mid=(anchor.footprint.high+anchor.footprint.low)*0.5f*anchor.scale;
            auto middle=anchor.position+anchor.rotation.rotate(Vector3f(mid.x,mid.y,0));
            auto wind=anchor.rotation.conjugate().rotate(Vector3f(snowWindX,snowWindY,0));
            int count=max(span.x,span.y)>2.3f?3:2;
            foreach(k;0..count) {
                uint seed=cast(uint)anchor.id*73u+cast(uint)k*101u;
                float angle=atan2(wind.y,wind.x)+k*2.25f+.65f*(variation(seed)-.5f);
                auto radial=Vector2f(cos(angle),sin(angle));
                auto local=Vector3f((span.x+0.1f)*radial.x,(span.y+0.1f)*radial.y,0);
                auto center=middle+anchor.rotation.rotate(local);
                auto rotated=anchor.rotation.rotate(Vector3f(radial.x,radial.y,0));
                auto direction=Vector2f(rotated.x,rotated.y).normalized();
                float base=clamp(max(span.x,span.y),0.7f,5.5f);
                float height=clamp(0.62f+0.12f*base+0.30f*variation(seed+17),0.75f,1.65f);
                addPatch(world,center,direction,clamp(0.85f+0.28f*base,1.0f,2.8f),
                    clamp(1.25f+0.55f*base,1.5f,4.8f),height*(k==0?1.0f:.78f),seed);
            }
        }
        if(!mesh.canRender) B.finalizeTerrainMesh(mesh);
        else {
            // TerrainMesh.prepareVAO allocates new buffers each time. Reuse ours.
            void update(GLuint buffer,scope const(void)[] data) {
                glBindBuffer(GL_ARRAY_BUFFER,buffer);
                if(resized) glBufferData(GL_ARRAY_BUFFER,data.length,null,GL_DYNAMIC_DRAW);
                glBufferSubData(GL_ARRAY_BUFFER,0,data.length,data.ptr);
            }
            update(mesh.vbo,cast(const(void)[])(resized?mesh.vertices:mesh.vertices[0..numVertices]));
            update(mesh.nbo,cast(const(void)[])(resized?mesh.normals:mesh.normals[0..numVertices]));
            update(mesh.tbo,cast(const(void)[])(resized?mesh.texcoords:mesh.texcoords[0..numVertices]));
            update(mesh.cbo,cast(const(void)[])(resized?mesh.coords:mesh.coords[0..numVertices]));
            // Buffer storage is independent of its current binding target.
            update(mesh.eao,cast(const(void)[])(resized?mesh.indices:mesh.indices[0..numFaces]));
            glBindBuffer(GL_ARRAY_BUFFER,0);
        }
    }

    void draw(ObjectState!B world,ref RenderInfo!B info,B.RenderContext rc) {
        prepare(world,info);
        if(!patches) return;
        GLboolean[4] oldMask;
        if(!rc.shadowMode) {
            glGetBooleani_v(GL_COLOR_WRITEMASK,6,oldMask.ptr);
            glColorMaski(6,GL_FALSE,GL_FALSE,GL_FALSE,GL_FALSE);
        }
        scope(exit) if(!rc.shadowMode) glColorMaski(6,oldMask[0],oldMask[1],oldMask[2],oldMask[3]);
        if(rc.shadowMode) {
            B.terrainShadowBackend.bind(null,rc);
            B.terrainShadowBackend.setModelViewMatrix(rc.viewMatrix);
        } else {
            surface.bind(rc);
            B.terrainMaterialBackend.setModelViewMatrix(rc.viewMatrix);
            B.terrainMaterialBackend.bindColor(world.map.color);
            B.terrainMaterialBackend.bindDiffuse(snow);
            B.terrainMaterialBackend.bindDetail(white);
            B.terrainMaterialBackend.bindEmission(white);
        }
        glBindVertexArray(mesh.vao);
        glDrawElements(GL_TRIANGLES,numFaces*3,GL_UNSIGNED_INT,null);
        glBindVertexArray(0);
        if(rc.shadowMode) B.terrainShadowBackend.unbind(null,rc);
        else surface.unbind(rc);
    }
}
