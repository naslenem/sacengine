// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_decorations;

import derelict.opengl;
import dagon.core.ownership : Owner;
import dagon.graphics.materials.shadeless : ShadelessColorBackend;
import dlib.core.memory : New, Delete;
import dlib.image.color : Color4f;
import dlib.math;
import dlib.math.portable;
import sacobject : SacObject;
import std.algorithm : min,max,clamp,sort;
import std.math : isFinite;
import util : Array,makeOnePixelImage;

enum decorationMaterials=10;
private enum { cord, gold, amber, ruby, jade, fir, firTips, ribbon, snow, ivory }

struct FestivePart(B) {
    SacObject!B object;
    Vector3f offset;
    Quaternionf rotation;
    float scale=1;
    Vector3f point(Vector3f p) { return offset+rotation.rotate(p*scale); }
}

// Renderer-only attachments keep rigid ornaments on their support and blend
// spanning garlands between supports when a spell moves them vertically.
struct DecorationAttachment {
    int a=-1,b=-1;
    float weight=0;
    Vector2f gradient=Vector2f(0,0);
}

private DecorationAttachment attachmentAt(Vector3f p,int a,int b,Vector3f start,Vector3f end) {
    DecorationAttachment result;
    if(a<0) return result;
    result.a=result.b=a;
    if(b<0 || a==b) return result;
    auto edge=end.xy-start.xy;
    float length=edge.lengthsqr;
    if(length<.0001f) return result;
    result.b=b;
    result.weight=clamp(dot(p.xy-start.xy,edge)/length,0.0f,1.0f);
    if(result.weight>0 && result.weight<1) result.gradient=edge/length;
    return result;
}

struct DecorationBulb {
    Vector3f position;
    int color;
    float glow,energy,radius;
    DecorationAttachment attachment;
}

Color4f[decorationMaterials] decorationPalette() {
    return [Color4f(.075f,.055f,.032f,1),Color4f(.62f,.39f,.12f,1),
        Color4f(1,.64f,.20f,1),Color4f(.95f,.075f,.028f,1),Color4f(.10f,.75f,.27f,1),
        Color4f(.065f,.20f,.09f,1),Color4f(.13f,.34f,.15f,1),
        Color4f(.53f,.025f,.04f,1),Color4f(.80f,.87f,.83f,1),Color4f(.82f,.94f,1,1)];
}

private int glass(int color) { return color==3?ivory:amber+color; }

struct DecorationShape(B) {
    Array!Vector3f vertices,normals;
    Array!Vector2f uv;
    Array!(uint[3]) faces;
    FestivePart!B transform;
    Array!DecorationAttachment attachments;
    int supportA=-1,supportB=-1;
    Vector3f bridgeStart,bridgeEnd;
    bool trackAttachments;

    uint vertex(Vector3f p,Vector3f n,Vector2f t) {
        uint i=cast(uint)vertices.length;
        auto position=transform.point(p);
        vertices~=position; normals~=transform.rotation.rotate(n); uv~=t;
        if(trackAttachments) attachments~=attachmentAt(position,supportA,supportB,bridgeStart,bridgeEnd);
        return i;
    }
    void tube(Vector3f a,Vector3f b,float r0,float r1,int sides=5) {
        if((b-a).lengthsqr<.000001f) return;
        auto forward=(b-a).normalized();
        auto right=cross(forward,abs(forward.z)<.85f?Vector3f(0,0,1):Vector3f(0,1,0)).normalized();
        auto up=cross(forward,right);
        uint start=cast(uint)vertices.length;
        foreach(j;0..sides+1) {
            float u=float(j)/sides,a0=2*pi!float*u;
            auto n=right*cos(a0)+up*sin(a0);
            vertex(a+r0*n,n,Vector2f(u,0)); vertex(b+r1*n,n,Vector2f(u,1));
        }
        foreach(j;0..sides) { uint a0=start+2*j,b0=a0+2; faces~=[a0,b0,b0+1]; faces~=[a0,b0+1,a0+1]; }
    }
    void globe(Vector3f center,float width,float height,int sides=8,int rows=4) {
        uint start=cast(uint)vertices.length;
        foreach(r;0..rows+1) foreach(j;0..sides+1) {
            float v=float(r)/rows,u=float(j)/sides,a=2*pi!float*u,s=sin(pi!float*v);
            vertex(center+Vector3f(width*max(.025f,s)*cos(a),width*max(.025f,s)*sin(a),(v-.5f)*height),
                Vector3f(cos(a)*s,sin(a)*s,-cos(pi!float*v)),Vector2f(u,v));
        }
        foreach(r;0..rows) foreach(j;0..sides) {
            uint a=start+r*(sides+1)+j,b=a+sides+1; faces~=[a,a+1,b]; faces~=[a+1,b+1,b];
        }
    }
    void ring(Vector3f center,Vector3f right,Vector3f up,float radius,float thickness,int count=24) {
        foreach(i;0..count) {
            float a=2*pi!float*i/count,b=2*pi!float*(i+1)/count;
            tube(center+radius*(cos(a)*right+sin(a)*up),center+radius*(cos(b)*right+sin(b)*up),thickness,thickness);
        }
    }
    void quad(Vector3f a,Vector3f b,Vector3f c,Vector3f d,Vector3f n) {
        auto start=vertex(a,n,Vector2f(0,0)); vertex(b,n,Vector2f(1,0));
        vertex(c,n,Vector2f(1,1)); vertex(d,n,Vector2f(0,1));
        faces~=[start,start+1,start+2]; faces~=[start,start+2,start+3];
    }
    void band(Vector3f a,Vector3f b,float width,Vector3f normal) {
        if((b-a).lengthsqr<.000001f) return;
        auto tangent=(b-a).normalized();
        auto right=cross(tangent,normal).normalized()*width*.5f;
        auto depth=normal*.045f;
        quad(a-right+depth,b-right+depth,b+right+depth,a+right+depth,normal);
        quad(a+right-depth,b+right-depth,b-right-depth,a-right-depth,-normal);
        quad(a-right-depth,b-right-depth,b-right+depth,a-right+depth,-right.normalized());
        quad(a+right+depth,b+right+depth,b+right-depth,a+right-depth,right.normalized());
    }
    void star(Vector3f center,Vector3f normal,float radius,float depth) {
        auto right=cross(Vector3f(0,0,1),normal).normalized(),up=Vector3f(0,0,1);
        uint start=cast(uint)vertices.length;
        foreach(side;0..2) {
            auto n=(side==0?1.0f:-1.0f)*normal;
            vertex(center+n*depth,n,Vector2f(.5f,.5f));
            foreach(i;0..10) {
                float a=pi!float*.5f+2*pi!float*i/10,r=radius*(i%2?.43f:1);
                vertex(center+normal*(side==0?depth:-depth)+r*(cos(a)*right+sin(a)*up),n,Vector2f(cos(a),sin(a)));
            }
            foreach(i;0..10) {
                uint a0=start+side*11,b0=a0+1+i,c0=a0+1+(i+1)%10;
                faces~=side==0?[a0,b0,c0]:[a0,c0,b0];
            }
        }
        foreach(i;0..10) { uint a=start+1+i,b=start+1+(i+1)%10; faces~=[a,a+11,b+11]; faces~=[a,b+11,b]; }
    }
}

private alias Shape=DecorationShape;

private struct Segment { Vector3f a,b; }
private alias LegCenters=Vector2f[3];
private struct Slice {
    Array!Segment segments;
    Vector2f center,extent;
    bool valid;
    Vector3f point(float z,float angle,float clearance,int leg=-1,LegCenters centers=LegCenters.init) {
        auto direction=Vector2f(cos(angle),sin(angle));
        auto origin=leg<0?center:centers[leg];
        float radius=-1;
        float cross2(Vector2f a,Vector2f b) { return a.x*b.y-a.y*b.x; }
        foreach(segment;segments.data) {
            if(leg>=0) {
                auto mid=(segment.a.xy+segment.b.xy)*.5f;
                int closest=0; foreach(k;1..3) if((mid-centers[k]).lengthsqr<(mid-centers[closest]).lengthsqr) closest=k;
                if(closest!=leg) continue;
            }
            auto a=segment.a.xy-origin,delta=segment.b.xy-segment.a.xy;
            float denominator=cross2(direction,delta);
            if(abs(denominator)<.000001f) continue;
            float t=cross2(a,delta)/denominator,u=cross2(a,direction)/denominator;
            if(t>=0 && u>=0 && u<=1) radius=max(radius,t);
        }
        if(radius<0) radius=leg<0?1/sqrt((direction.x/max(.1f,extent.x))^^2+(direction.y/max(.1f,extent.y))^^2):.65f;
        auto xy=origin+(radius+clearance)*direction;
        return Vector3f(xy.x,xy.y,z);
    }
    Vector2f[3] legs(Vector2f[3] seeds) {
        foreach(iteration;0..8) {
            Vector2f[3] sum; int[3] count;
            sum[]=Vector2f(0,0);
            foreach(segment;segments.data) foreach(p;[segment.a.xy,segment.b.xy]) {
                int best=0; foreach(k;1..3) if((p-seeds[k]).lengthsqr<(p-seeds[best]).lengthsqr) best=k;
                sum[best]+=p; ++count[best];
            }
            foreach(k;0..3) if(count[k]) seeds[k]=sum[k]/count[k];
        }
        return seeds;
    }
}

private class Surface(B) {
    SacObject!B object;
    Vector3f low,high,solidLow,solidHigh;
    private struct Triangle { Vector3f[3] p; }
    private Triangle[][3] legTriangles;
    Vector3f[3] legLow,legHigh;
    bool hasLegs;
    this(SacObject!B object) {
        this.object=object;
        low=solidLow=Vector3f(float.infinity,float.infinity,float.infinity); high=solidHigh=-low;
        foreach(i,mesh;object.meshes[0]) {
            auto blending=B.blending(object.materials[i]);
            bool solid=blending!=B.Blending.Additive && blending!=B.Blending.Transparent;
            foreach(p;mesh.vertices) foreach(j;0..3) {
                low[j]=min(low[j],p[j]); high[j]=max(high[j],p[j]);
                if(solid) { solidLow[j]=min(solidLow[j],p[j]); solidHigh[j]=max(solidHigh[j],p[j]); }
            }
        }
        if(!isFinite(solidHigh.z)) { solidLow=low; solidHigh=high; }
        if(object.isManalith) splitLegs();
    }
    private void splitLegs() {
        // All five native manaliths have three disconnected support meshes
        // and a separate mana orb. Weld UV seams, then follow each real leg.
        Array!Vector3f positions; Array!uint parents; Array!(uint[3]) faces;
        uint[long[3]] welded;
        uint root(uint id) { while(parents[id]!=id) { parents[id]=parents[parents[id]]; id=parents[id]; } return id; }
        foreach(mesh;object.meshes[0]) foreach(face;mesh.indices) {
            uint[3] ids;
            foreach(j;0..3) {
                auto p=mesh.vertices[face[j]];
                long[3] key=[cast(long)round(p.x*10000),cast(long)round(p.y*10000),cast(long)round(p.z*10000)];
                if(auto found=key in welded) ids[j]=*found;
                else { ids[j]=cast(uint)positions.length; welded[key]=ids[j]; positions~=p; parents~=ids[j]; }
            }
            parents[root(ids[1])]=root(ids[0]); parents[root(ids[2])]=root(ids[0]); faces~=ids;
        }
        Triangle[][uint] groups;
        foreach(face;faces.data) groups[root(face[0])]~=Triangle([positions[face[0]],positions[face[1]],positions[face[2]]]);
        int count;
        foreach(triangles;groups) {
            auto lo=Vector3f(float.infinity,float.infinity,float.infinity),hi=-lo;
            foreach(triangle;triangles) foreach(p;triangle.p) foreach(j;0..3) { lo[j]=min(lo[j],p[j]); hi[j]=max(hi[j],p[j]); }
            if(lo.z>2 || hi.z-lo.z<6 || count>=3) continue;
            legTriangles[count]=triangles; legLow[count]=lo; legHigh[count]=hi; ++count;
        }
        hasLegs=count==3;
    }
    Slice legSlice(float z,int leg) {
        Slice result;
        auto low=Vector2f(float.infinity,float.infinity),high=-low;
        foreach(triangle;legTriangles[leg]) {
            Vector3f[2] points; int count;
            foreach(j;0..3) {
                auto a=triangle.p[j],b=triangle.p[(j+1)%3];
                if(abs(b.z-a.z)<.0001f || z<min(a.z,b.z) || z>max(a.z,b.z)) continue;
                auto p=a+(z-a.z)/(b.z-a.z)*(b-a);
                if(count==0 || (p-points[0]).lengthsqr>.000001f) points[count++]=p;
                if(count==2) break;
            }
            if(count!=2) continue;
            result.segments~=Segment(points[0],points[1]);
            foreach(p;points) foreach(j;0..2) { low[j]=min(low[j],p[j]); high[j]=max(high[j],p[j]); }
        }
        result.valid=result.segments.length>0;
        result.center=result.valid?(low+high)*.5f:(legLow[leg].xy+legHigh[leg].xy)*.5f;
        result.extent=result.valid?(high-low)*.5f:Vector2f(.5f,.5f);
        return result;
    }
    Slice slice(float z,bool onlySolid=false) {
        Slice result;
        Vector2f low=Vector2f(float.infinity,float.infinity),high=-low;
        foreach(i,mesh;object.meshes[0]) {
            auto blending=B.blending(object.materials[i]);
            if(onlySolid && (blending==B.Blending.Additive || blending==B.Blending.Transparent)) continue;
            foreach(face;mesh.indices) {
                Vector3f[2] points; int count;
                foreach(j;0..3) {
                    auto a=mesh.vertices[face[j]],b=mesh.vertices[face[(j+1)%3]];
                    if(abs(b.z-a.z)<.0001f || z<min(a.z,b.z) || z>max(a.z,b.z)) continue;
                    auto p=a+(z-a.z)/(b.z-a.z)*(b-a);
                    if(count==0 || (p-points[0]).lengthsqr>.000001f) points[count++]=p;
                    if(count==2) break;
                }
                if(count<2) continue;
                result.segments~=Segment(points[0],points[1]);
                foreach(p;points) foreach(j;0..2) { low[j]=min(low[j],p[j]); high[j]=max(high[j],p[j]); }
            }
        }
        result.valid=result.segments.length>0;
        if(result.valid) { result.center=(low+high)*.5f; result.extent=(high-low)*.5f; }
        else { result.center=(this.low.xy+this.high.xy)*.5f; result.extent=(this.high.xy-this.low.xy)*.5f; }
        return result;
    }
    Vector3f point(float z,float angle,float clearance=.65f) { return slice(z).point(z,angle,clearance); }

    float topAt(Vector2f p,float fallback) {
        float top=-float.infinity;
        foreach(mesh;object.meshes[0]) foreach(face;mesh.indices) {
            auto a=mesh.vertices[face[0]],b=mesh.vertices[face[1]],c=mesh.vertices[face[2]];
            auto u=b.xy-a.xy,v=c.xy-a.xy,q=p-a.xy;
            float det=u.x*v.y-u.y*v.x;
            if(abs(det)<.00001f) continue;
            float s=(q.x*v.y-q.y*v.x)/det,t=(u.x*q.y-u.y*q.x)/det;
            if(s>=-.001f && t>=-.001f && s+t<=1.001f) top=max(top,a.z+s*(b.z-a.z)+t*(c.z-a.z));
        }
        return isFinite(top)?top:fallback;
    }

    // A vertical radial section locates both edges of the actual roof. The
    // lower silhouette carries the hanging garlands, including Pyro's teeth.
    Vector3f rim(float angle,bool inner=false,bool top=false) {
        auto center=(low.xy+high.xy)*.5f;
        auto direction=Vector2f(cos(angle),sin(angle));
        Array!Vector3f cuts;
        float radius=inner?float.infinity:-float.infinity;
        foreach(mesh;object.meshes[0]) foreach(face;mesh.indices) foreach(j;0..3) {
            auto a=mesh.vertices[face[j]],b=mesh.vertices[face[(j+1)%3]];
            float da=(a.x-center.x)*direction.y-(a.y-center.y)*direction.x;
            float db=(b.x-center.x)*direction.y-(b.y-center.y)*direction.x;
            if(abs(da-db)<.000001f || da*db>0) continue;
            auto p=a+da/(da-db)*(b-a);
            float r=dot(p.xy-center,direction);
            if(r<.1f) continue;
            cuts~=Vector3f(r,p.z,0);
            radius=inner?min(radius,r):max(radius,r);
        }
        if(!isFinite(radius)) return point(low.z+(high.z-low.z)*.3f,angle,.4f);
        float z=top?-float.infinity:float.infinity;
        foreach(p;cuts.data) if(abs(p.x-radius)<.55f) z=top?max(z,p.y):min(z,p.y);
        auto xy=center+(radius+(inner?-.40f:.48f))*direction;
        return Vector3f(xy.x,xy.y,z+.08f);
    }
}

private struct Design {
    int family;
    float turns=2.8f,leaf=.42f,swag=3.0f;
    int roofLights=112,roofPendants=24;
    static Design forTag(char[4] tag) {
        Design d;
        switch(tag) {
            case "tpyp": d.family=0; d.turns=3.2f; d.leaf=.48f; break;
            case "abla": case "caup": d.family=1; d.turns=2.5f; d.leaf=.53f; d.roofPendants=20; break;
            case "tipj": d.family=2; d.turns=2.7f; d.roofLights=80; d.roofPendants=16; d.swag=2.4f; break;
            case "tprc": d.family=3; d.turns=3.4f; d.leaf=.32f; d.swag=2.3f; d.roofPendants=28; break;
            case "baac": case "bauc": d.family=4; d.turns=2.8f; d.leaf=.46f; break;
            default: d.family=1; break;
        }
        return d;
    }
    int color(int i) const {
        if(family==3) return i%5==0?2:(i%3==0?0:3);
        return i%7==1?1:(i%7==4?2:0);
    }
}

private struct Builder(B) {
    Shape!B[decorationMaterials] shapes;
    Array!DecorationBulb bulbs;
    FestivePart!B transform;
    Design design;
    FestivePart!B[] supports;
    private int supportA=-1,supportB=-1;
    private Vector3f bridgeStart,bridgeEnd;
    private static Surface!B[SacObject!B] surfaces;

    static Surface!B surface(SacObject!B object) {
        if(auto s=object in surfaces) return *s;
        return surfaces[object]=new Surface!B(object);
    }
    void setPart(FestivePart!B part) {
        transform=part; supportA=supportB=-1;
        foreach(i,p;supports) if(p.object is part.object && p.offset==part.offset &&
            p.rotation==part.rotation && p.scale==part.scale) { supportA=supportB=cast(int)i; break; }
        foreach(ref shape;shapes) {
            shape.transform=part; shape.supportA=supportA; shape.supportB=supportB;
            shape.trackAttachments=supports.length>1 && supports.length<=32;
        }
    }
    void identity() { FestivePart!B p; p.offset=Vector3f(0,0,0); p.rotation=Quaternionf.identity(); setPart(p); }

    private int nearestSupport(Vector3f p) {
        int found=-1; float closest=float.infinity;
        foreach(i,part;supports) {
            if(part.object.isAltar || part.object.isAltarRing) continue;
            auto distance=(p.xy-part.offset.xy).lengthsqr;
            if(distance<closest) { closest=distance; found=cast(int)i; }
        }
        return found;
    }
    private void bridge(Vector3f a,Vector3f b) {
        supportA=nearestSupport(a); supportB=nearestSupport(b);
        bridgeStart=a; bridgeEnd=b;
        foreach(ref shape;shapes) {
            shape.supportA=supportA; shape.supportB=supportB;
            shape.bridgeStart=a; shape.bridgeEnd=b;
        }
    }
    private DecorationAttachment attachment(Vector3f p) {
        return attachmentAt(transform.point(p),supportA,supportB,bridgeStart,bridgeEnd);
    }

    void bulb(Vector3f p,int color,float size=1,bool lantern=false,bool illuminate=false) {
        int material=glass(color);
        if(lantern) {
            shapes[material].globe(p,.29f*size,.65f*size,8,5);
            shapes[gold].tube(p+Vector3f(0,0,.48f*size),p+Vector3f(0,0,.30f*size),.045f*size,.36f*size,8);
            shapes[gold].tube(p-Vector3f(0,0,.30f*size),p-Vector3f(0,0,.49f*size),.36f*size,.04f*size,8);
            foreach(z;[-.30f,.30f]) shapes[gold].ring(p+Vector3f(0,0,z*size),Vector3f(1,0,0),Vector3f(0,1,0),.33f*size,.035f*size,8);
            foreach(j;0..4) {
                float a=j*pi!float*.5f;
                auto radial=Vector3f(cos(a),sin(a),0)*size;
                shapes[cord].tube(p+.30f*radial+Vector3f(0,0,.29f*size),p+.37f*radial,.035f*size,.035f*size);
                shapes[cord].tube(p+.37f*radial,p+.30f*radial-Vector3f(0,0,.29f*size),.035f*size,.035f*size);
            }
        } else {
            shapes[material].globe(p,.22f*size,.47f*size);
            shapes[gold].tube(p+Vector3f(0,0,.19f*size),p+Vector3f(0,0,.30f*size),.10f*size,.085f*size);
        }
        bulbs~=DecorationBulb(transform.point(p),color,size*(lantern?1.2f:.72f)*transform.scale,
            illuminate?size*(lantern?1.0f:.38f):0,(lantern?4.7f:3.1f)*transform.scale,attachment(p));
    }
    void pendant(Vector3f anchor,int color,float size=1.6f,float drop=1.4f) {
        auto p=anchor-Vector3f(0,0,drop);
        shapes[cord].tube(anchor,p+Vector3f(0,0,.48f*size),.055f,.045f);
        bulb(p,color,size,true,true);
    }
    void star(Vector3f p,Vector3f normal,float size=2.0f,int color=0) {
        shapes[gold].star(p,normal,size,.12f);
        shapes[glass(color)].star(p+normal*.17f,normal,size*.70f,.035f);
        shapes[glass(color)].star(p-normal*.17f,-normal,size*.70f,.035f);
        bulbs~=DecorationBulb(transform.point(p),color,size*1.25f*transform.scale,1.8f,5.2f,attachment(p));
    }
    void bow(Vector3f p,Vector3f normal,float size) {
        auto right=cross(Vector3f(0,0,1),normal).normalized(),up=Vector3f(0,0,1);
        foreach(side;[-1.0f,1.0f]) {
            Vector3f previous;
            foreach(i;0..25) {
                float t=float(i)/24;
                auto q=p+size*(right*(side*(.10f+sin(pi!float*t)))+up*(.40f*sin(2*pi!float*t)))+normal*(.08f*sin(pi!float*t));
                if(i) shapes[ribbon].band(previous,q,.36f*size,normal);
                previous=q;
            }
            auto a=p,b=p+size*(right*side*.42f-up*.8f),c=p+size*(right*side*.30f-up*1.55f);
            shapes[ribbon].band(a,b,.32f*size,normal); shapes[ribbon].band(b,c,.32f*size,normal);
        }
        shapes[gold].globe(p+normal*.1f,.22f*size,.36f*size);
    }
    void garland(scope const(Vector3f)[] points,float width,int lightEvery=3,float lightSize=1.2f) {
        foreach(i,p;points) {
            if(i) { shapes[fir].tube(points[i-1],p,width*.24f,width*.24f); shapes[gold].tube(points[i-1]+Vector3f(0,0,.08f),p+Vector3f(0,0,.08f),.035f,.035f,4); }
            auto tangent=i+1<points.length?points[i+1]-p:p-points[i-1];
            if(tangent.lengthsqr<.00001f) continue;
            tangent=tangent.normalized();
            auto side=cross(tangent,abs(tangent.z)<.9f?Vector3f(0,0,1):Vector3f(0,1,0)).normalized();
            auto up=cross(tangent,side);
            shapes[i%3==0?firTips:fir].globe(p,width*.80f,width*1.4f,6,3);
            foreach(j;0..5) {
                float a=i*1.73f+j*2*pi!float/5;
                auto radial=side*cos(a)+up*sin(a);
                auto end=p+radial*(width*1.35f)+tangent*(width*.60f);
                shapes[j%2?fir:firTips].tube(p-tangent*.12f,end,width*.27f,.012f,4);
                if(i%4==0 && radial.z>.1f) shapes[snow].tube(end-radial*.16f,end,.065f,.014f,4);
            }
            if(lightEvery>0 && i%lightEvery==0) {
                auto q=p-Vector3f(0,0,.40f);
                shapes[cord].tube(p,q+Vector3f(0,0,.25f*lightSize),.03f,.03f,4);
                bulb(q,design.color(cast(int)i/lightEvery),lightSize,false,i%(lightEvery*12)==0);
            }
        }
    }
    void wreath(Vector3f p,Vector3f normal,float radius) {
        auto right=cross(Vector3f(0,0,1),normal).normalized(),up=Vector3f(0,0,1);
        Vector3f[] points;
        foreach(i;0..49) { float a=2*pi!float*i/48; points~=p+radius*(cos(a)*right+sin(a)*up); }
        garland(points,.34f,4,1.0f);
        bow(p+up*radius,normal,.95f);
        star(p,normal,radius*.48f,0);
    }

    void base(FestivePart!B part) {
        setPart(part); auto s=surface(part.object);
        float z=clamp(s.high.z*.57f,1.0f,1.8f);
        Vector3f[] points;
        foreach(i;0..97) {
            float a=2*pi!float*i/96;
            auto p=s.point(z,a,.62f);
            foreach(j;1..7) {
                auto lower=s.point(max(.08f,z-.16f*j),a,.62f);
                auto center=(s.low.xy+s.high.xy)*.5f;
                if((lower.xy-center).lengthsqr>(p.xy-center).lengthsqr) { p.x=lower.x; p.y=lower.y; }
            }
            points~=p;
        }
        garland(points,.28f,3,.95f);
        foreach(i;0..8) pendant(points[i*12],design.color(i),1.05f,.60f);
        auto front=s.point(z,-pi!float*.5f,.90f);
        bow(front,Vector3f(0,-1,0),.85f);
    }
    Vector3f pillar(FestivePart!B part,float ceiling,Vector3f assemblyCenter) {
        setPart(part); auto s=surface(part.object);
        float bottom=max(.75f,s.low.z+.6f),top=min(s.high.z*.85f,(ceiling-part.offset.z)/part.scale-1.0f);
        top=max(bottom+2.0f,top);
        Vector3f[] points;
        foreach(i;0..145) {
            float t=float(i)/144,z=bottom+(top-bottom)*t;
            points~=s.point(z,2*pi!float*(design.turns*t+.08f),.64f);
        }
        garland(points,design.leaf,4,1.25f);
        auto outward=part.offset-assemblyCenter; outward.z=0;
        if(outward.lengthsqr<.01f) outward=Vector3f(0,-1,0);
        outward=outward.normalized();
        auto local=part.rotation.conjugate().rotate(outward);
        float a=atan2(local.y,local.x),middle=bottom+(top-bottom)*.60f;
        auto face=s.point(middle,a,1.0f);
        wreath(face,local,design.family==2?1.85f:2.15f);
        foreach(k;0..3) {
            float z=bottom+(top-bottom)*(.22f+.28f*k);
            auto anchor=s.point(z,a,.95f);
            pendant(anchor,design.color(k+1),1.55f,1.1f);
        }
        return part.point(s.point(top-.25f,a,.65f));
    }
    void roof(FestivePart!B part) {
        setPart(part); auto s=surface(part.object);
        Vector3f[] outer,inner;
        enum count=224;
        foreach(i;0..count+1) {
            float a=2*pi!float*i/count;
            outer~=s.rim(a);
            inner~=s.rim(a,true);
        }
        garland(outer,design.leaf*1.25f,2,1.45f);
        garland(inner,design.leaf,4,1.35f);
        Vector3f[] topOuter,topInner;
        foreach(i;0..count+1) {
            float a=2*pi!float*i/count;
            topOuter~=s.rim(a,false,true)+Vector3f(0,0,.32f);
            topInner~=s.rim(a,true,true)+Vector3f(0,0,.32f);
        }
        garland(topOuter,design.leaf,3,1.40f);
        garland(topInner,design.leaf,4,1.30f);
        foreach(i;0..design.roofPendants) {
            int j=i*count/design.roofPendants;
            pendant(outer[j],design.color(i),1.9f,1.6f+(.5f*(i%2)));
        }
        foreach(i;0..12) pendant(inner[i*count/12],design.color(i),1.7f,2.0f);
        // Repeated draped bays sit beneath the real eaves; larger gold stars
        // make the silhouette legible from normal ground-level game cameras.
        int bays=design.family==2?6:8;
        foreach(bay;0..bays) {
            Vector3f[] swag;
            foreach(j;0..33) {
                float t=float(j)/32,a=2*pi!float*(bay+t)/bays;
                auto p=s.rim(a); p.z-=.25f+design.swag*sin(pi!float*t);
                swag~=p;
            }
            garland(swag,.29f,4,1.25f);
            auto p=swag[16];
            auto normal=Vector3f(cos(2*pi!float*(bay+.5f)/bays),sin(2*pi!float*(bay+.5f)/bays),0);
            star(p-Vector3f(0,0,1.9f)+normal*.15f,normal,2.0f,design.family==3?3:0);
            shapes[gold].tube(p,p-Vector3f(0,0,.30f),.07f,.07f);
            bow(swag[0]+normal*.1f,normal,1.45f);
            float a=2*pi!float*(bay+.5f)/bays;
            auto upper=s.rim(a,false,true),lower=s.rim(a);
            auto center=(upper+lower)*.5f;
            center=s.point(center.z,a,.85f);
            float wreathRadius=clamp((upper.z-lower.z)*.32f,1.65f,3.5f);
            wreath(center,normal,wreathRadius);
            // Crown stars stand on short metal supports outside the upper lip.
            auto crown=upper+normal*.15f+Vector3f(0,0,2.7f);
            shapes[gold].tube(upper,crown-Vector3f(0,0,1.8f),.12f,.09f);
            star(crown,normal,2.7f,design.family==3?3:0);
            // Radial strands conform to the sloping top triangles, rather than
            // cutting through the roof or hanging above its snowy surface.
            auto outside=s.rim(a,false,true)-normal*1.0f;
            auto inside=s.rim(a,true,true)+normal*1.0f;
            Vector3f[] spoke;
            foreach(k;0..33) {
                float t=float(k)/32;
                auto q=outside+(inside-outside)*t;
                q.z=s.topAt(q.xy,q.z)+.38f;
                spoke~=q;
            }
            garland(spoke,design.leaf*.85f,4,1.2f);
            if(design.family==3) foreach(j;0..8) {
                auto q=swag[j*4];
                shapes[ivory].tube(q,q-Vector3f(0,0,.8f+.6f*(j%3)),.12f,.018f,5);
            }
        }
    }
    void festoons(scope const(Vector3f)[] tops) {
        identity();
        if(tops.length!=4) return;
        // Sort the actual supports by angle, including Stratos' diamond plan.
        Vector3f[4] ordered;
        auto middle=(tops[0]+tops[1]+tops[2]+tops[3])*.25f;
        foreach(i,p;tops) ordered[i]=p;
        ordered[].sort!((a,b)=>atan2(a.y-middle.y,a.x-middle.x)<atan2(b.y-middle.y,b.x-middle.x));
        foreach(i;0..4) {
            auto a=ordered[i],b=ordered[(i+1)%4];
            bridge(a,b);
            Vector3f[] curve;
            foreach(j;0..65) { float t=float(j)/64; curve~=a+(b-a)*t-Vector3f(0,0,design.swag*sin(pi!float*t)); }
            garland(curve,.38f,4,1.4f);
            auto normal=(curve[32]-middle); normal.z=0; normal=normal.normalized();
            auto p=curve[32];
            shapes[gold].tube(p,p-Vector3f(0,0,1.1f),.07f,.07f);
            star(p-Vector3f(0,0,2.0f),normal,1.7f);
            pendant(curve[16],design.color(i),1.75f,1.7f);
            pendant(curve[48],design.color(i+3),1.75f,1.7f);
        }
    }
    void manalith(FestivePart!B part) {
        setPart(part); auto s=surface(part.object);
        switch(part.object.tag) {
            case "amyp": design=Design.forTag("tpyp"); break;
            case "namj": design=Design.forTag("tipj"); break;
            case "mats": design=Design.forTag("tprc"); break;
            case "anam": design=Design.forTag("baac"); break;
            default: design=Design.forTag("abla"); break;
        }
        if(!s.hasLegs) return;
        Vector3f[3] upper;
        foreach(k;0..3) {
            float bottom=max(1.0f,s.legLow[k].z+.8f),top=s.legHigh[k].z*.87f;
            Vector3f[] trail;
            foreach(i;0..121) {
                float t=float(i)/120,z=bottom+(top-bottom)*t;
                trail~=s.legSlice(z,k).point(z,2*pi!float*(2.4f*t+k/3.0f),.53f);
            }
            garland(trail,.27f,4,1.0f);
            float middle=bottom+(top-bottom)*.55f;
            auto cut=s.legSlice(middle,k);
            auto normal=Vector3f(cut.center.x,cut.center.y,0).normalized();
            float angle=atan2(normal.y,normal.x);
            wreath(cut.point(middle,angle,.82f),normal,1.05f);
            float lampZ=bottom+(top-bottom)*.82f;
            pendant(s.legSlice(lampZ,k).point(lampZ,angle,.85f),design.color(k),1.25f,1.0f);
            float tieZ=min(top-.3f,9.0f);
            upper[k]=s.legSlice(tieZ,k).point(tieZ,angle,.58f);
        }
        foreach(k;0..3) {
            auto a=upper[k],b=upper[(k+1)%3];
            Vector3f[] curve;
            foreach(i;0..33) { float t=float(i)/32; curve~=a+(b-a)*t-Vector3f(0,0,1.2f*sin(pi!float*t)); }
            garland(curve,.25f,4,1.1f);
            pendant(curve[16],design.color(k+2),1.4f,1.1f);
        }
    }
}

// The model belongs to a renderer slot, not the simulation. Its VBOs are reused
// when terrain movement, construction or a different map changes the assembly.
class FestiveDecorationModel(B) {
    B.Mesh[decorationMaterials] meshes;
    B.Mesh glowMesh;
    Array!DecorationBulb bulbs;
    private FestivePart!B[] previous;
    private char[4] previousTag;
    private FestivePart!B[] referenceParts;
    private Vector3f[][decorationMaterials] referenceVertices,referenceNormals;
    private DecorationAttachment[][decorationMaterials] attachments;
    private DecorationBulb[] referenceBulbs;
    private bool layoutReady;
    uint triangles;

    private static void resize(T)(ref T[] values,size_t count) {
        if(values.length==count) return;
        if(values.length) Delete(values);
        values=count?New!(T[])(count):null;
    }
    private bool canMoveSupports(scope const(FestivePart!B)[] parts) {
        if(!layoutReady || parts.length!=referenceParts.length || parts.length>32) return false;
        foreach(i,p;parts) {
            auto old=referenceParts[i];
            if(p.object !is old.object || p.offset.x!=old.offset.x || p.offset.y!=old.offset.y ||
                p.rotation!=old.rotation || p.scale!=old.scale) return false;
        }
        return true;
    }
    private void moveSupports(scope const(FestivePart!B)[] parts) {
        float[32] shifts=0;
        foreach(i,p;parts) shifts[i]=p.offset.z-referenceParts[i].offset.z;
        float displacement(DecorationAttachment a) {
            if(a.a<0) return 0;
            return shifts[a.a]+(shifts[a.b]-shifts[a.a])*a.weight;
        }
        GLint previousBuffer;
        glGetIntegerv(GL_ARRAY_BUFFER_BINDING,&previousBuffer);
        scope(exit) glBindBuffer(GL_ARRAY_BUFFER,previousBuffer);
        void stream(GLuint buffer,scope const(void)[] data) {
            glBindBuffer(GL_ARRAY_BUFFER,buffer);
            glBufferData(GL_ARRAY_BUFFER,data.length,data.ptr,GL_STREAM_DRAW);
        }
        foreach(i,mesh;meshes) {
            if(!mesh || !mesh.vertices.length) continue;
            foreach(j,original;referenceVertices[i]) mesh.vertices[j].z=original.z+displacement(attachments[i][j]);
            stream(mesh.vbo,cast(const(void)[])mesh.vertices);
            if(referenceNormals[i].length) {
                foreach(j,original;referenceNormals[i]) {
                    auto a=attachments[i][j];
                    if(a.a>=0 && a.b>=0 && a.a!=a.b) {
                        auto gradient=a.gradient*(shifts[a.b]-shifts[a.a]);
                        mesh.normals[j]=gradient.lengthsqr>0?
                            (original-Vector3f(gradient.x,gradient.y,0)*original.z).normalized():original;
                    } else mesh.normals[j]=original;
                }
                stream(mesh.nbo,cast(const(void)[])mesh.normals);
            }
        }
        foreach(i,original;referenceBulbs) {
            bulbs[i].position.z=original.position.z+displacement(original.attachment);
            foreach(j;0..4) glowMesh.vertices[4*i+j]=bulbs[i].position;
        }
        if(referenceBulbs.length) stream(glowMesh.vbo,cast(const(void)[])glowMesh.vertices);
    }
    bool rebuild(scope FestivePart!B[] parts,bool altar,char[4] baseTag) {
        bool same=parts.length==previous.length && previousTag==baseTag;
        if(same) foreach(i,p;parts) {
            auto old=previous[i];
            if(p.object !is old.object || p.offset!=old.offset || p.rotation!=old.rotation || p.scale!=old.scale) { same=false; break; }
        }
        if(same) return false;
        if(previousTag==baseTag && canMoveSupports(parts)) {
            moveSupports(parts); previous[]=parts; return true;
        }
        Builder!B builder; builder.design=Design.forTag(baseTag); builder.supports=parts;
        if(altar) {
            float ceiling=float.infinity;
            Vector3f middle=Vector3f(0,0,0); int pillars;
            foreach(p;parts) if(p.object.isAltarRing)
                ceiling=min(ceiling,p.offset.z+Builder!B.surface(p.object).low.z*p.scale);
            if(!isFinite(ceiling)) ceiling=20;
            foreach(p;parts) if(!p.object.isAltar && !p.object.isAltarRing) { middle+=p.offset; ++pillars; }
            if(pillars) middle/=pillars;
            Vector3f[] tops;
            foreach(p;parts) {
                if(p.object.isAltar) builder.base(p);
                else if(p.object.isAltarRing) builder.roof(p);
                else tops~=builder.pillar(p,ceiling,middle);
            }
            builder.festoons(tops);
        } else foreach(p;parts) builder.manalith(p);
        upload(builder.shapes,builder.bulbs.data,decorationPalette());
        previous=parts.dup; previousTag=baseTag;
        // A one-part manalith moves through the model origin; it needs no
        // per-vertex attachment cache. Reserve that memory for assemblies.
        if(parts.length>1 && parts.length<=32) {
            referenceParts=parts.dup;
            foreach(i,mesh;meshes) {
                referenceVertices[i]=mesh.vertices.dup;
                attachments[i]=builder.shapes[i].attachments.data.dup;
                assert(attachments[i].length==mesh.vertices.length);
                referenceNormals[i]=null;
                foreach(a;attachments[i]) if(a.a>=0 && a.a!=a.b) { referenceNormals[i]=mesh.normals.dup; break; }
            }
            referenceBulbs=bulbs.data.dup; layoutReady=true;
        } else {
            referenceParts=null; referenceBulbs=null;
            foreach(i;0..decorationMaterials) {
                referenceVertices[i]=null; referenceNormals[i]=null; attachments[i]=null;
            }
        }
        return true;
    }

    // Shared upload path for altar ornaments and local festive scenery.
    void upload(ref DecorationShape!B[decorationMaterials] shapes,
        scope const(DecorationBulb)[] lights,Color4f[decorationMaterials] palette) {
        layoutReady=false; previous=null;
        triangles=0;
        foreach(i,ref shape;shapes) {
            if(!meshes[i]) meshes[i]=B.makeMesh(0,0);
            auto mesh=meshes[i];
            resize(mesh.vertices,shape.vertices.length); resize(mesh.normals,shape.normals.length);
            resize(mesh.texcoords,shape.uv.length); resize(mesh.indices,shape.faces.length);
            mesh.vertices[]=shape.vertices.data; mesh.normals[]=shape.normals.data;
            mesh.texcoords[]=shape.uv.data; mesh.indices[]=shape.faces.data;
            B.finalizeMesh(mesh); triangles+=cast(uint)shape.faces.length;
        }
        bulbs.length=0; foreach(light;lights) bulbs~=light;
        if(!glowMesh) glowMesh=B.makeColorMesh(bulbs.length*4,bulbs.length*2);
        resize(glowMesh.vertices,bulbs.length*4); resize(glowMesh.normals,bulbs.length*4);
        resize(glowMesh.texcoords,bulbs.length*4); resize(glowMesh.colors,bulbs.length*4); resize(glowMesh.indices,bulbs.length*2);
        foreach(i,bulb;bulbs.data) {
            foreach(j;0..4) {
                glowMesh.vertices[4*i+j]=bulb.position;
                glowMesh.normals[4*i+j]=Vector3f(bulb.glow,0,0);
                glowMesh.texcoords[4*i+j]=Vector2f((j==1||j==2)?1:0,j>=2?1:0);
                glowMesh.colors[4*i+j]=palette[glass(bulb.color)];
            }
            uint v=cast(uint)i*4; glowMesh.indices[2*i]=[v,v+1,v+2]; glowMesh.indices[2*i+1]=[v,v+2,v+3];
        }
        B.finalizeMesh(glowMesh);
    }
}

private class DecorationGlowBackend : ShadelessColorBackend {
    this(Owner owner) { super(owner); }
    override string vertexShaderSrc() { return q{
        #version 330 core
        layout(location=0) in vec3 va_Vertex;
        layout(location=1) in vec3 va_Normal;
        layout(location=2) in vec2 va_Texcoord;
        layout(location=3) in vec4 va_Color;
        uniform mat4 modelViewMatrix,projectionMatrix;
        out vec2 texCoord;
        out vec4 vertexColor;
        void main() {
            vec4 eye=modelViewMatrix*vec4(va_Vertex,1);
            eye.xy+=(2.0*va_Texcoord-1.0)*va_Normal.x;
            texCoord=va_Texcoord; vertexColor=va_Color;
            gl_Position=projectionMatrix*eye;
        }
    }; }
    override string fragmentShaderSrc() { return q{
        #version 330 core
        in vec2 texCoord;
        in vec4 vertexColor;
        uniform float energy,alpha;
        layout(location=0) out vec4 frag_color;
        layout(location=1) out vec4 frag_luma;
        layout(location=2) out vec4 frag_information;
        void main() {
            float r=length(2.0*texCoord-1.0);
            float glow=0.33*exp(-4.5*r*r)*(1.0-smoothstep(0.5,1.0,r));
            if(glow<0.001) discard;
            frag_color=vec4(pow(vertexColor.rgb,vec3(2.2))*energy,glow*alpha);
            frag_luma=vec4(0); frag_information=vec4(0);
        }
    }; }
}

struct DecorationRenderer(B) {
    private B.Material[decorationMaterials] materials;
    private B.Material glowMaterial,shadowMaterial;
    private Color4f[decorationMaterials] colors;
    private B.Texture[decorationMaterials] textures;
    private bool customPalette;
    void setPalette(Color4f[decorationMaterials] palette) {
        assert(!materials[0]); colors=palette; customPalette=true;
    }
    void setTexture(uint index,B.Texture texture) {
        assert(!materials[0]); textures[index]=texture;
    }
    private void initialize() {
        if(materials[0]) return;
        auto palette=customPalette?colors:decorationPalette();
        foreach(i;0..decorationMaterials) {
            auto m=B.makeMaterial(B.defaultMaterialBackend);
            auto texture=textures[i]?textures[i]:B.makeTexture(makeOnePixelImage(palette[i]));
            m.diffuse=texture; m.roughness=i==gold?.32f:(i==ribbon?.46f:.84f); m.metallic=i==gold?.70f:0;
            if(i==amber || i==ruby || i==jade || i==ivory) { m.emission=texture; m.energy=3.5f; }
            materials[i]=m;
        }
        glowMaterial=B.makeMaterial(New!DecorationGlowBackend(B.scene.assetManager));
        glowMaterial.depthWrite=false; glowMaterial.blending=B.Blending.Additive;
    }
    void drawShadow(FestiveDecorationModel!B model,Vector3f origin,B.RenderContext rc) {
        if(!rc.shadowMode) return;
        if(!shadowMaterial) shadowMaterial=B.makeMaterial(B.scene.shadowMap.sb);
        shadowMaterial.bind(rc);
        shadowMaterial.backend.setTransformation(origin,Quaternionf.identity(),rc);
        foreach(i,mesh;model.meshes) {
            if(i==amber || i==ruby || i==jade || i==ivory) continue;
            if(mesh && mesh.indices.length) mesh.render(rc);
        }
        shadowMaterial.unbind(rc);
    }
    void draw(FestiveDecorationModel!B model,Vector3f origin,B.RenderContext rc,float seconds) {
        if(rc.shadowMode) return;
        initialize();
        GLboolean[4] oldMask; glGetBooleani_v(GL_COLOR_WRITEMASK,6,oldMask.ptr);
        glColorMaski(6,GL_FALSE,GL_FALSE,GL_FALSE,GL_FALSE);
        scope(exit) glColorMaski(6,oldMask[0],oldMask[1],oldMask[2],oldMask[3]);
        foreach(i,mesh;model.meshes) {
            if(!mesh || !mesh.indices.length) continue;
            auto m=materials[i];
            if(i==amber || i==ruby || i==jade || i==ivory) m.energy=3.5f*(.95f+.05f*sin(seconds*.55f+i));
            m.bind(rc); m.backend.setTransformation(origin,Quaternionf.identity(),rc);
            mesh.render(rc); m.unbind(rc);
        }
    }
    void drawGlow(FestiveDecorationModel!B model,Vector3f origin,B.RenderContext rc,float seconds) {
        if(rc.shadowMode || !model.glowMesh) return;
        initialize();
        GLboolean[4][2] oldMasks;
        foreach(i;0..2) { glGetBooleani_v(GL_COLOR_WRITEMASK,i+1,oldMasks[i].ptr); glColorMaski(i+1,GL_FALSE,GL_FALSE,GL_FALSE,GL_FALSE); }
        scope(exit) foreach(i,mask;oldMasks) glColorMaski(cast(GLuint)i+1,mask[0],mask[1],mask[2],mask[3]);
        glowMaterial.energy=1.0f*(.95f+.05f*sin(seconds*.55f));
        glowMaterial.bind(rc); glowMaterial.backend.setTransformation(origin,Quaternionf.identity(),rc);
        model.glowMesh.render(rc); glowMaterial.unbind(rc);
    }
}
