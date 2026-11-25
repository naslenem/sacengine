// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_caps;

import dagon.core.ownership : Owner;
import dagon.graphics.gbuffer : GeometryPassBackend;
import derelict.opengl;
import dlib.core.memory : New;
import dlib.geometry.frustum : Frustum;
import dlib.geometry.sphere : Sphere;
import dlib.image : SuperImage;
import dlib.image.color : Color4f;
import dlib.math;
import dlib.math.portable;
import renderer : RenderInfo;
import sacobject : SacObject;
import state : ObjectState, StaticObjectFlags, buildingById;
import std.algorithm : min,max,clamp;
import std.math : isFinite;
import std.string : replace;
import util : Array,makeOnePixelImage;

// Geometry belongs exclusively to the renderer. Samples are projected onto
// the real, opaque mesh; the mesh, map heights and collision shapes stay intact.
struct SnowCapStyle {
    float depth=.68f;
    float slope=.48f;
    float overhang=.30f;
}

private float grain(Vector2f p) {
    // Fixed spatial variation, independent of both gameplay RNG and view.
    return .5f+.27f*sin(p.x*.79f+p.y*.43f)+.16f*sin(p.x*1.63f-p.y*1.12f);
}

private struct SnowSample {
    float height=-float.infinity;
    float slope;
    Vector3f normal;
}

class SnowCapModel(B) {
    B.Mesh mesh;
    uint triangles;
    Vector3f low,high;
    Vector3f center;
    float radius=0;
    private Vector3f right,forward,up;
    private SnowCapStyle style;
    private float step;
    private int width,height;
    private SnowSample[] samples;
    private Array!Vector3f points,bases,outward,baseNormals;
    private Array!(uint[3]) faces;

    this(SacObject!B object,Vector3f up=Vector3f(0,0,1),SnowCapStyle style=SnowCapStyle.init) {
        this.style=style; this.up=up.normalized();
        right=cross(abs(up.y)<.85f?Vector3f(0,1,0):Vector3f(1,0,0),up).normalized();
        forward=cross(up,right);
        if(object.isSaxs || !object.meshes.length) return;
        low=Vector3f(float.infinity,float.infinity,float.infinity); high=-low;
        foreach(part;object.meshes[0]) foreach(p;part.vertices) {
            auto q=project(p);
            foreach(j;0..3) { low[j]=min(low[j],q[j]); high[j]=max(high[j],q[j]); }
        }
        auto span=high-low;
        // Small foliage sprites retain the lightweight shader coating. Very
        // large backdrop meshes must not become a new terrain-sized heightfield.
        if(!isFinite(span.z) || span.z<1.5f || min(span.x,span.y)<.65f || max(span.x,span.y)>180) return;
        step=clamp(max(span.x,span.y)/110.0f,.24f,.85f);
        low.x=floor(low.x/step)*step-step; low.y=floor(low.y/step)*step-step;
        width=cast(int)ceil((high.x-low.x)/step)+2;
        height=cast(int)ceil((high.y-low.y)/step)+2;
        samples=new SnowSample[width*height];
        foreach(i,part;object.meshes[0]) {
            auto material=object.materials[i];
            if(!material) continue;
            auto blend=B.blending(material);
            if(blend==B.Blending.Additive || blend==B.Blending.Transparent) continue;
            SuperImage texture;
            if(auto input="diffuse" in material.inputs) if(input.texture) texture=input.texture.image;
            foreach(face;part.indices) {
                Vector3f[3] p;
                Vector2f[3] uv;
                foreach(j;0..3) { p[j]=project(part.vertices[face[j]]); uv[j]=part.texcoords[face[j]]; }
                raster(p,uv,texture);
            }
        }
        build();
        // Temporary projection buffers are not retained per scenery model.
        samples=null; points=typeof(points).init; bases=typeof(bases).init;
        outward=typeof(outward).init; baseNormals=typeof(baseNormals).init; faces=typeof(faces).init;
    }

    private Vector3f project(Vector3f p) { return Vector3f(dot(p,right),dot(p,forward),dot(p,up)); }
    private Vector3f unproject(Vector3f p) { return right*p.x+forward*p.y+up*p.z; }

    private static bool solid(SuperImage texture,Vector2f uv) {
        if(!texture || texture.channels!=4 || texture.bitDepth!=8) return true;
        int x=cast(int)floor((uv.x-floor(uv.x))*texture.width);
        int y=cast(int)floor((uv.y-floor(uv.y))*texture.height);
        auto alpha=texture.data[4*(y*texture.width+x)+3];
        // Respect leaf/branch alpha cutouts instead of coating card rectangles.
        return alpha>180;
    }

    private void raster(Vector3f[3] p,Vector2f[3] uv,SuperImage texture) {
        auto normal=cross(p[1]-p[0],p[2]-p[0]);
        if(normal.lengthsqr<.000001f || normal.z<=.00001f) return;
        float slope=normal.z/normal.length;
        int x0=clamp(cast(int)floor((min(p[0].x,min(p[1].x,p[2].x))-low.x)/step),0,width-1);
        int x1=clamp(cast(int)ceil((max(p[0].x,max(p[1].x,p[2].x))-low.x)/step),0,width-1);
        int y0=clamp(cast(int)floor((min(p[0].y,min(p[1].y,p[2].y))-low.y)/step),0,height-1);
        int y1=clamp(cast(int)ceil((max(p[0].y,max(p[1].y,p[2].y))-low.y)/step),0,height-1);
        float area=(p[1].x-p[0].x)*(p[2].y-p[0].y)-(p[2].x-p[0].x)*(p[1].y-p[0].y);
        foreach(y;y0..y1+1) foreach(x;x0..x1+1) {
            auto q=Vector2f(low.x+x*step,low.y+y*step);
            auto a=p[1].xy-q,b=p[2].xy-q;
            float u=(a.x*b.y-a.y*b.x)/area;
            a=p[2].xy-q; b=p[0].xy-q;
            float v=(a.x*b.y-a.y*b.x)/area,w=1-u-v;
            if(min(u,min(v,w))<-.00001f) continue;
            if(!solid(texture,uv[0]*u+uv[1]*v+uv[2]*w)) continue;
            float z=p[0].z*u+p[1].z*v+p[2].z*w;
            ref sample=samples[y*width+x];
            if(z>sample.height) sample=SnowSample(z,slope,normal/normal.length);
        }
    }

    private void build() {
        // Only the highest receiving surface at each sample is exposed to snow.
        // Grid triangles across holes or vertical level changes are rejected.
        auto indices=new uint[samples.length]; indices[]=uint.max;
        uint vertex(int i) {
            if(indices[i]!=uint.max) return indices[i];
            auto p=Vector3f(low.x+(i%width)*step,low.y+(i/width)*step,samples[i].height);
            auto thickness=style.depth*(.74f+.40f*grain(p.xy));
            auto id=cast(uint)points.length;
            points~=p+Vector3f(0,0,thickness); bases~=p; outward~=Vector3f(0,0,0);
            baseNormals~=samples[i].normal;
            return indices[i]=id;
        }
        void triangle(int a,int b,int c) {
            foreach(i;[a,b,c]) if(samples[i].slope<style.slope || !isFinite(samples[i].height)) return;
            float lo=min(samples[a].height,min(samples[b].height,samples[c].height));
            float hi=max(samples[a].height,max(samples[b].height,samples[c].height));
            if(hi-lo>step*2.2f+.12f) return;
            faces~=[vertex(a),vertex(b),vertex(c)];
        }
        foreach(y;0..height-1) foreach(x;0..width-1) {
            int a=y*width+x,b=a+1,c=a+width,d=c+1;
            triangle(a,b,d); triangle(a,d,c);
        }
        if(!faces.length) return;

        struct Edge { uint a,b; int count; }
        Edge[ulong] edges;
        foreach(face;faces.data) foreach(j;0..3) {
            uint a=face[j],b=face[(j+1)%3];
            ulong key=(cast(ulong)min(a,b)<<32)|max(a,b);
            if(auto edge=key in edges) ++edge.count;
            else edges[key]=Edge(a,b,1);
        }
        // Round the raster staircase without moving the edge off its original
        // supporting plane. Preserve junctions where separate snow patches meet.
        auto neighbours=new uint[2][points.length];
        auto degree=new int[points.length];
        foreach(edge;edges) if(edge.count==1) {
            if(degree[edge.a]<2) neighbours[edge.a][degree[edge.a]]=edge.b;
            if(degree[edge.b]<2) neighbours[edge.b][degree[edge.b]]=edge.a;
            ++degree[edge.a]; ++degree[edge.b];
        }
        auto original=bases.data.dup,next=bases.data.dup;
        foreach(iteration;0..3) {
            foreach(i,p; bases.data) {
                next[i]=p;
                if(degree[i]!=2) continue;
                auto target=p*.4f+(bases[neighbours[i][0]]+bases[neighbours[i][1]])*.3f;
                auto shift=target.xy-original[i].xy;
                if(shift.length>step*.55f) shift*=step*.55f/shift.length;
                target.x=original[i].x+shift.x; target.y=original[i].y+shift.y;
                auto n=baseNormals[i];
                target.z=original[i].z-(n.x*shift.x+n.y*shift.y)/n.z;
                next[i]=target;
            }
            bases.data[]=next;
        }
        foreach(i;0..points.length) points[i]+=bases[i]-original[i];
        foreach(edge;edges) if(edge.count==1) {
            auto delta=bases[edge.b]-bases[edge.a];
            auto n=Vector3f(delta.y,-delta.x,0).normalized();
            outward[edge.a]+=n; outward[edge.b]+=n;
        }
        auto topCount=points.length;
        auto shoulder=new uint[topCount],hem=new uint[topCount];
        shoulder[]=hem[]=uint.max;
        foreach(i;0..topCount) if(outward[i].lengthsqr>.001f) {
            auto n=outward[i].normalized();
            float thickness=points[i].z-bases[i].z;
            // A rounded lip folds down to the supporting model. No open white
            // sheets hovering over the roof or the sides of a tree canopy.
            points[i]-=Vector3f(0,0,thickness*.24f);
            auto bulge=n*style.overhang*thickness;
            shoulder[i]=cast(uint)points.length;
            points~=bases[i]+bulge+Vector3f(0,0,thickness*.34f);
            hem[i]=cast(uint)points.length;
            points~=bases[i]-n*.035f-Vector3f(0,0,.055f);
        }
        foreach(edge;edges) if(edge.count==1) {
            uint a=edge.a,b=edge.b;
            if(shoulder[a]==uint.max || shoulder[b]==uint.max) continue;
            faces~=[a,shoulder[a],shoulder[b]]; faces~=[a,shoulder[b],b];
            faces~=[shoulder[a],hem[a],hem[b]]; faces~=[shoulder[a],hem[b],shoulder[b]];
        }
        mesh=B.makeMesh(points.length,faces.length);
        foreach(i,p;points.data) { mesh.vertices[i]=unproject(p); mesh.texcoords[i]=p.xy*.25f; }
        mesh.indices[]=faces.data;
        mesh.generateNormals(); B.finalizeMesh(mesh);
        triangles=cast(uint)faces.length;
        // Bound the finished mesh, including the rounded lip and overhang.
        // These local-space bounds are shared by every instance of this cap.
        auto minimum=Vector3f(float.infinity,float.infinity,float.infinity),maximum=-minimum;
        foreach(p;mesh.vertices) foreach(j;0..3) {
            minimum[j]=min(minimum[j],p[j]); maximum[j]=max(maximum[j],p[j]);
        }
        center=(minimum+maximum)*.5f;
        foreach(p;mesh.vertices) radius=max(radius,(p-center).lengthsqr);
        radius=sqrt(radius)+.01f;
    }
}

private class SnowCapBackend : GeometryPassBackend {
    this(Owner owner) { super(owner); }
    override string fragmentShaderSrc() {
        auto shader=super.fragmentShaderSrc().replace("float geomMask = float(layer > 0);",q{
            float grain=fract(sin(dot(floor(texCoord*340.0),vec2(12.9898,78.233)))*43758.5453);
            diffuseColor.rgb*=0.93+0.07*grain;
            rms.rg=vec2(0.97,0.0);
            N=normalize(eyeNormal);
            float geomMask = float(layer > 0);
        });
        // Dagon passes shader source to OpenGL without an explicit length.
        return shader~"\0";
    }
}

struct SnowCapRenderer(B) {
    private B.Material surface,shadow;
    private GLboolean[4] informationMask;

    void bind(B.RenderContext rc) {
        if(!surface) {
            surface=B.makeMaterial(New!SnowCapBackend(B.scene.assetManager));
            surface.diffuse=B.makeTexture(makeOnePixelImage(Color4f(.84f,.90f,.95f,1)));
            surface.roughness=.97f; surface.metallic=0; surface.energy=0;
            shadow=B.makeMaterial(B.scene.shadowMap.sb);
        }
        if(!rc.shadowMode) {
            glGetBooleani_v(GL_COLOR_WRITEMASK,6,informationMask.ptr);
            glColorMaski(6,GL_FALSE,GL_FALSE,GL_FALSE,GL_FALSE);
        }
        (rc.shadowMode?shadow:surface).bind(rc);
    }

    void unbind(B.RenderContext rc) {
        (rc.shadowMode?shadow:surface).unbind(rc);
        if(!rc.shadowMode) glColorMaski(6,informationMask[0],informationMask[1],informationMask[2],informationMask[3]);
    }

    void draw(SnowCapModel!B cap,Vector3f p,Quaternionf rotation,float scale,B.RenderContext rc,bool materialBound=false) {
        if(!cap || !cap.mesh) return;
        // Standalone previews can still draw one cap. The world renderer keeps
        // the shared material bound for the whole pass instead of per object.
        if(!materialBound) bind(rc);
        scope(exit) if(!materialBound) unbind(rc);
        auto m=rc.shadowMode?shadow:surface;
        m.backend.setTransformationScaled(p,rotation,Vector3f(scale,scale,scale),rc);
        cap.mesh.render(rc);
    }
}

struct ChristmasCaps(B) {
    private struct Cached {
        SacObject!B object;
        short[3] up;
        SnowCapModel!B model;
    }
    private Array!Cached models;
    private SnowCapRenderer!B renderer;

    private SnowCapModel!B model(SacObject!B object,Quaternionf rotation) {
        auto up=rotation.conjugate().rotate(Vector3f(0,0,1));
        short[3] key;
        foreach(j;0..3) key[j]=cast(short)round(up[j]*1000);
        foreach(ref cached;models.data) if(cached.object is object && cached.up==key) return cached.model;
        auto cap=new SnowCapModel!B(object,up);
        models~=Cached(object,key,cap);
        return cap;
    }

    void draw(ObjectState!B world,ref RenderInfo!B info,B.RenderContext rc) {
        // rc.frustum can still describe the main camera during shadow passes.
        // Extract this pass's volume so off-screen casters are kept whenever
        // they intersect the current shadow map, independently of the camera.
        auto frustum=Frustum(rc.projectionMatrix*rc.viewMatrix);
        bool bound=false;
        scope(exit) if(bound) renderer.unbind(rc);
        foreach(ref objects;world.obj.opaqueObjects.staticObjects.data) {
            if(!objects.length || objects.sacObject.isSaxs) continue;
            foreach(j;0..objects.length) {
                if(objects.flagss[j]&StaticObjectFlags.hovering) continue;
                auto p=objects.positions[j];
                if(world.fogOfWar3d && !world.positionExploredBySide(info.renderSide,p)) {
                    int side=world.buildingById!((ref building)=>building.side,()=>-1)(objects.buildingIds[j]);
                    if(side!=info.renderSide) continue;
                }
                auto rotation=objects.rotations[j];
                auto scale=objects.scales[j];
                auto cap=model(objects.sacObject,rotation);
                if(!cap || !cap.mesh) continue;
                auto center=p+rotation.rotate(cap.center*scale);
                if(!frustum.intersectsSphere(Sphere(center,cap.radius*abs(scale)))) continue;
                if(!bound) { renderer.bind(rc); bound=true; }
                renderer.draw(cap,p,rotation,scale,rc,true);
            }
        }
    }
}
