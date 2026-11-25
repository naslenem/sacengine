// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_grove;

import christmas_decorations : DecorationShape,DecorationBulb,DecorationRenderer,
    FestiveDecorationModel,FestivePart,decorationMaterials,decorationPalette;
import dlib.image : SuperImage,image;
import dlib.image.color : Color4f;
import dlib.math;
import dlib.math.portable;
import std.algorithm : min,max,clamp;
import std.math : pow;
import util : Array,facingQuaternion;

private enum { bark, metal, amber, ruby, jade, needles, tips, cloth, snow, ivory }
enum GroveStyle { wild,lanterns,ceremonial }

int groveFamily(char[4] tag) {
    switch(tag) {
        case "tpyp": return 0;
        case "abla": case "caup": return 1;
        case "tipj": return 2;
        case "tprc": return 3;
        case "baac": case "bauc": return 4;
        default: return 1;
    }
}

Color4f[decorationMaterials] grovePalette(int family) {
    auto p=decorationPalette();
    p[bark]=Color4f(.105f,.075f,.045f,1);
    p[metal]=Color4f(.72f,.40f,.12f,1);
    p[amber]=Color4f(1,.60f,.14f,1);
    p[needles]=Color4f(.055f,.19f,.085f,1);
    p[tips]=Color4f(.13f,.32f,.15f,1);
    p[cloth]=Color4f(.57f,.035f,.055f,1);
    p[snow]=Color4f(.84f,.90f,.94f,1);
    switch(family) {
        case 1:
            p[bark]=Color4f(.19f,.12f,.055f,1);
            p[metal]=Color4f(.72f,.59f,.24f,1);
            p[needles]=Color4f(.035f,.19f,.075f,1); p[tips]=Color4f(.14f,.38f,.15f,1);
            p[amber]=Color4f(.95f,.91f,.38f,1); p[jade]=Color4f(.19f,1,.40f,1);
            break;
        case 2:
            p[bark]=Color4f(.28f,.29f,.245f,1); p[metal]=Color4f(.50f,.37f,.17f,1);
            p[needles]=Color4f(.10f,.18f,.12f,1); p[tips]=Color4f(.22f,.31f,.18f,1);
            p[cloth]=Color4f(.36f,.12f,.045f,1); p[jade]=Color4f(.17f,.57f,.86f,1);
            break;
        case 3:
            p[bark]=Color4f(.24f,.32f,.36f,1); p[metal]=Color4f(.55f,.72f,.82f,1);
            p[needles]=Color4f(.055f,.15f,.20f,1); p[tips]=Color4f(.12f,.29f,.36f,1);
            p[cloth]=Color4f(.13f,.27f,.49f,1);
            p[amber]=Color4f(.60f,.88f,1,1); p[ruby]=Color4f(.50f,.30f,.94f,1);
            p[jade]=Color4f(.12f,.94f,.83f,1); p[ivory]=Color4f(.80f,.96f,1,1);
            break;
        case 4:
            p[bark]=Color4f(.13f,.095f,.16f,1); p[metal]=Color4f(.70f,.64f,.49f,1);
            p[needles]=Color4f(.065f,.075f,.10f,1); p[tips]=Color4f(.15f,.135f,.21f,1);
            p[cloth]=Color4f(.40f,.035f,.105f,1);
            p[amber]=Color4f(.94f,.68f,.29f,1); p[jade]=Color4f(.65f,.20f,.90f,1);
            p[ivory]=Color4f(.95f,.85f,.64f,1);
            break;
        default: break;
    }
    return p;
}

private float hash(uint n) {
    n^=n>>16; n*=0x7feb352du; n^=n>>15; n*=0x846ca68bu; n^=n>>16;
    return (n&65535u)/65535.0f;
}

private SuperImage surfaceTexture(int material,Color4f color) {
    auto result=image(32,32,4);
    foreach(y;0..32) foreach(x;0..32) {
        float noise=hash(cast(uint)(x+37*y)),v=.91f+.09f*noise;
        if(material==bark) v=.76f+.11f*sin(x*1.2f+1.5f*sin(y*.25f))+.17f*noise;
        if(material==cloth) v=.84f+.08f*noise+.04f*(x%2)+.04f*(y%2);
        if(material==needles || material==tips) v=.83f+.13f*noise+.04f*sin(x*1.7f+y*.7f);
        result[x,y]=Color4f(clamp(color.r*v,0.0f,1.0f),clamp(color.g*v,0.0f,1.0f),clamp(color.b*v,0.0f,1.0f),1);
    }
    return result;
}

private int glass(int color) { return color==3?ivory:amber+color; }

struct GroveLayout {
    float scale=1;
    float facing=0;
    float[8] roots=0;
    float[8] gifts=0;
    bool[8] giftVisible=true;
}

// All coordinates are local, with height samples supplied by the placement
// planner. The same model generator is used for native previews and the game.
class FestiveGroveModel(B) : FestiveDecorationModel!B {
    int family;
    GroveStyle style;
    GroveLayout layout;
    float height,radius;
    this(int family,GroveStyle style=GroveStyle.lanterns,GroveLayout layout=GroveLayout.init) {
        build(family,style,layout);
    }
    void build(int family,GroveStyle style,GroveLayout layout) {
        this.family=family; this.style=style; this.layout=layout;
        GroveBuilder!B builder;
        builder.family=family; builder.style=style; builder.layout=layout;
        builder.height=style==GroveStyle.ceremonial?33.0f:style==GroveStyle.wild?25.0f:27.0f;
        builder.radius=style==GroveStyle.ceremonial?10.0f:style==GroveStyle.wild?7.3f:8.7f;
        if(family==2) builder.radius*=.94f;
        height=builder.height*layout.scale+3.5f*layout.scale;
        radius=(builder.radius+1.5f)*layout.scale;
        FestivePart!B transform;
        transform.offset=Vector3f(0,0,0); transform.rotation=facingQuaternion(layout.facing); transform.scale=layout.scale;
        builder.transform=transform;
        foreach(ref shape;builder.shapes) shape.transform=transform;
        builder.tree(); builder.presents();
        upload(builder.shapes,builder.bulbs.data,grovePalette(family));
    }
    Color4f lightColor(int code) { return grovePalette(family)[glass(code)]; }
}

private struct GroveBuilder(B) {
    DecorationShape!B[decorationMaterials] shapes;
    Array!DecorationBulb bulbs;
    FestivePart!B transform;
    GroveLayout layout;
    GroveStyle style;
    int family;
    float height,radius;

    private int color(int i) {
        if(family==3) return i%5==0?2:3;
        if(family==4) return i%5==0?2:i%3==0?1:0;
        if(family==1) return i%4==0?2:0;
        return i%8==0?1:i%11==3?2:0;
    }
    private Vector3f trunk(float z) {
        return Vector3f(.055f*z+1.0f*sin(z*.23f),.65f*sin(z*.31f),z);
    }
    private float crownRadius(float z) {
        float t=clamp(z/height,0.0f,1.0f);
        return radius*pow(1-t,.78f)+.25f;
    }
    private void ellipsoid(int material,Vector3f center,Vector3f along,Vector3f across,
        float length,float width,float depth,int sides=8,int rows=4) {
        auto up=cross(along,across).normalized();
        auto shape=&shapes[material]; uint first=cast(uint)shape.vertices.length;
        foreach(r;0..rows+1) foreach(j;0..sides+1) {
            float v=float(r)/rows,u=float(j)/sides,a=2*pi!float*u,s=max(.012f,sin(pi!float*v)),c=-cos(pi!float*v);
            auto p=center+s*(length*cos(a)*along+width*sin(a)*across)+up*(depth*c);
            auto n=(along*(s*cos(a)/length)+across*(s*sin(a)/width)+up*(c/depth)).normalized();
            shape.vertex(p,n,Vector2f(u,v));
        }
        foreach(r;0..rows) foreach(j;0..sides) {
            uint a=first+r*(sides+1)+j,b=a+sides+1;
            shape.faces~=[a,a+1,b]; shape.faces~=[a+1,b+1,b];
        }
    }
    private void snowCap(Vector3f center,Vector3f along,Vector3f across,
        float length,float width,float leafHeight,float depth) {
        auto shape=&shapes[snow]; uint first=cast(uint)shape.vertices.length;
        enum sides=12,rings=4;
        shape.vertex(center+Vector3f(0,0,leafHeight+depth),Vector3f(0,0,1),Vector2f(.5f,.5f));
        foreach(r;1..rings+1) foreach(j;0..sides) {
            float t=float(r)/rings,a=2*pi!float*j/sides;
            float root=sqrt(max(.01f,1-.87f*.87f*t*t));
            auto offset=.87f*t*(length*cos(a)*along+width*sin(a)*across);
            float z=leafHeight*root+depth*(1-t*t)-.025f;
            float slope=leafHeight*.87f*.87f*t/root+2*depth*t;
            auto normal=(Vector3f(0,0,1)+along*(slope*cos(a)/(.87f*length))+across*(slope*sin(a)/(.87f*width))).normalized();
            shape.vertex(center+offset+Vector3f(0,0,z),normal,Vector2f(.5f+.5f*t*cos(a),.5f+.5f*t*sin(a)));
        }
        foreach(j;0..sides) shape.faces~=[first,first+1+j,first+1+(j+1)%sides];
        foreach(r;0..rings-1) foreach(j;0..sides) {
            uint a=first+1+r*sides+j,b=first+1+r*sides+(j+1)%sides;
            shape.faces~=[a,a+sides,b+sides]; shape.faces~=[a,b+sides,b];
        }
    }
    private void lamp(Vector3f p,int c,float size,bool cage=false,bool illuminate=false) {
        if(cage) {
            shapes[glass(c)].globe(p,.24f*size,.60f*size,8,4);
            shapes[metal].tube(p+Vector3f(0,0,.44f*size),p+Vector3f(0,0,.27f*size),.055f*size,.34f*size,8);
            shapes[metal].tube(p-Vector3f(0,0,.27f*size),p-Vector3f(0,0,.42f*size),.34f*size,.06f*size,8);
            foreach(j;0..4) {
                float a=j*pi!float/2;
                auto radial=Vector3f(cos(a),sin(a),0)*.30f*size;
                shapes[metal].tube(p+radial+Vector3f(0,0,.27f*size),p+radial-Vector3f(0,0,.27f*size),.035f*size,.035f*size,4);
            }
            shapes[metal].ring(p+Vector3f(0,0,.48f*size),Vector3f(1,0,0),Vector3f(0,0,1),.12f*size,.025f*size,10);
        } else {
            shapes[glass(c)].globe(p,.17f*size,.38f*size,8,4);
            shapes[metal].tube(p+Vector3f(0,0,.13f*size),p+Vector3f(0,0,.25f*size),.08f*size,.06f*size,5);
        }
        bulbs~=DecorationBulb(transform.point(p),c,size*(cage?1.3f:.62f)*layout.scale,
            illuminate?(cage?1.25f:.55f):0,cage?5.5f:3.5f);
    }
    private void star(Vector3f p,float size) {
        foreach(normal;[Vector3f(0,-1,0),Vector3f(1,0,0)]) {
            shapes[metal].star(p,normal,size,.16f);
            shapes[glass(family==3?3:0)].star(p+normal*.20f,normal,size*.72f,.045f);
            shapes[glass(family==3?3:0)].star(p-normal*.20f,-normal,size*.72f,.045f);
        }
        bulbs~=DecorationBulb(transform.point(p),family==3?3:0,size*1.5f*layout.scale,1.9f,6);
    }
    private void bow(Vector3f p,Vector3f normal,float size) {
        auto right=cross(Vector3f(0,0,1),normal).normalized(),up=Vector3f(0,0,1);
        foreach(sign;[-1.0f,1.0f]) {
            Vector3f previous;
            foreach(i;0..17) {
                float t=float(i)/16;
                auto q=p+size*(right*sign*(.10f+sin(pi!float*t))+up*.35f*sin(2*pi!float*t))+normal*.10f*sin(pi!float*t);
                if(i) shapes[cloth].band(previous,q,.26f*size,normal);
                previous=q;
            }
            shapes[cloth].band(p,p+size*(right*sign*.4f-up*1.15f),.24f*size,normal);
        }
        shapes[metal].globe(p+normal*.10f,.15f*size,.27f*size,8,4);
    }

    void tree() {
        foreach(i;0..30) {
            float z=height*i/30;
            shapes[bark].tube(trunk(z),trunk(height*(i+1)/30),1.0f*(1-z/height)+.10f,.98f*(1-(i+1)/30.0f)+.08f,9);
        }
        foreach(i;0..8) {
            float a=2*pi!float*i/8;
            auto end=Vector3f(cos(a)*3.5f,sin(a)*3.5f,layout.roots[i]+.08f);
            auto mid=Vector3f(cos(a)*1.8f,sin(a)*1.8f,.55f+layout.roots[i]*.45f);
            shapes[bark].tube(trunk(.65f),mid,.68f,.38f,7); shapes[bark].tube(mid,end,.38f,.055f,7);
        }
        rootSnow();
        int tiers=style==GroveStyle.wild?5:style==GroveStyle.ceremonial?11:9;
        int branches=style==GroveStyle.wild?6:style==GroveStyle.ceremonial?10:8;
        foreach(tier;0..tiers) {
            float z=2.7f+tier*(height-4.2f)/max(1,tiers-1);
            foreach(j;0..branches) {
                uint seed=cast(uint)(tier*83+j*11+1);
                float a=2*pi!float*j/branches+tier*.68f+.16f*hash(seed);
                auto along=Vector3f(cos(a),sin(a),0),across=Vector3f(-sin(a),cos(a),0);
                float length=crownRadius(z)*(.83f+.18f*hash(seed+23));
                auto start=trunk(z),elbow=start+along*(length*.54f)-Vector3f(0,0,.30f);
                auto end=start+along*length+Vector3f(0,0,.45f+.6f*hash(seed+9));
                shapes[bark].tube(start,elbow,.27f,.14f,6); shapes[bark].tube(elbow,end,.14f,.03f,6);
                int clusters=style==GroveStyle.wild?2:3;
                foreach(k;0..clusters) {
                    float t=.33f+.60f*k/max(1,clusters-1);
                    auto center=start+along*(length*t)+Vector3f(0,0,.25f*t*t);
                    float leafLength=(style==GroveStyle.wild?1.9f:2.25f)*(1-z/height*.60f);
                    float leafWidth=(style==GroveStyle.wild?.72f:1.20f)*(1-z/height*.5f);
                    float depth=(style==GroveStyle.wild?.55f:.92f)*(1-z/height*.35f);
                    ellipsoid((j+k+tier)%3==0?tips:needles,center,along,across,leafLength,leafWidth,depth);
                    if((j+tier+k)%5!=1) snowCap(center,along,across,leafLength,leafWidth,depth,.27f+.18f*hash(seed+cast(uint)k));
                    if(k==clusters-1 && tier<tiers-1 && j%2==0) {
                        auto anchor=center+along*(leafLength*.65f)-Vector3f(0,0,.15f);
                        auto p=anchor-Vector3f(0,0,1.15f);
                        shapes[bark].tube(anchor,p+Vector3f(0,0,.52f),.035f,.03f,4);
                        lamp(p,color(j+tier),1.2f,true,j%4==0);
                    }
                }
                // Dense, pointed side shoots break the smooth leaf silhouette
                // into a fir branch rather than a stack of broad flat leaves.
                foreach(k;0..6) foreach(sign;[-1.0f,1.0f]) {
                    float t=.22f+.70f*k/5;
                    auto p=start+along*(length*t)+Vector3f(0,0,.2f*t*t);
                    float width=(1.22f-.12f*k)*(1-z/height*.4f);
                    auto twigTip=p+along*(.90f+.25f*hash(seed+cast(uint)k))+across*(sign*width)-Vector3f(0,0,.3f);
                    shapes[(j+k)%3==0?tips:needles].tube(p,twigTip,.25f*(1-z/height*.4f),.012f,5);
                }
                if(style==GroveStyle.ceremonial && j%3==0) star(end+Vector3f(0,0,.6f),.63f);
            }
        }
        shapes[needles].tube(trunk(height-2.2f),trunk(height+.25f),.70f,.025f,9);
        // Two rising helices of warm lamps keep the tree readable from every
        // side; the path follows its taper and crooked centre line.
        int count=style==GroveStyle.wild?120:style==GroveStyle.ceremonial?240:180;
        Vector3f previous;
        foreach(i;0..count+1) {
            float t=float(i)/count,z=3.0f+t*(height-4.5f),a=t*2*pi!float*3.8f;
            float r=crownRadius(z)+.24f;
            auto p=trunk(z)+Vector3f(r*cos(a),r*sin(a),0);
            if(i) { shapes[bark].tube(previous,p,.055f,.055f,4); shapes[metal].tube(previous+Vector3f(0,0,.10f),p+Vector3f(0,0,.10f),.025f,.025f,4); }
            if(i%2==0) lamp(p-Vector3f(0,0,.22f),color(i/2),1.15f,false,i%24==0);
            previous=p;
        }
        auto crown=trunk(height);
        shapes[metal].tube(crown-Vector3f(0,0,1),crown+Vector3f(0,0,1.2f),.09f,.055f,6);
        star(crown+Vector3f(0,0,1.5f),style==GroveStyle.ceremonial?2.6f:2.1f);
        shapes[metal].ring(crown+Vector3f(0,0,1.5f),Vector3f(1,0,0),Vector3f(0,0,1),2.35f,.08f,32);
        bow(trunk(4.0f)+Vector3f(0,-1.1f,.3f),Vector3f(0,-1,0),1.25f);
        if(family==3) foreach(i;0..12) {
            float a=2*pi!float*i/12;
            auto p=trunk(9)+Vector3f(cos(a)*6.2f,sin(a)*6.2f,-1.0f);
            shapes[ivory].tube(p,p-Vector3f(0,0,1.2f+.5f*hash(i+17)),.12f,.012f,5);
        }
        if(family==4) foreach(sign;[-1.0f,1.0f]) {
            auto a=trunk(height-2),b=a+Vector3f(sign*1.8f,0,.7f),c=b+Vector3f(sign*.4f,0,1.5f);
            shapes[metal].tube(a,b,.27f,.16f,7); shapes[metal].tube(b,c,.16f,.02f,7);
        }
    }

    private void rootSnow() {
        auto shape=&shapes[snow]; uint first=cast(uint)shape.vertices.length;
        enum sides=32,rings=4;
        shape.vertex(Vector3f(0,0,.78f),Vector3f(0,0,1),Vector2f(.5f,.5f));
        foreach(r;1..rings+1) foreach(j;0..sides) {
            float t=float(r)/rings,a=2*pi!float*j/sides;
            float u=float(j)/4; int sector=cast(int)u;
            float ground=layout.roots[sector%8]*(1-(u-sector))+layout.roots[(sector+1)%8]*(u-sector);
            float radius=3.5f*t*(1+.06f*sin(3*a));
            float z=t*ground+.78f*pow(max(0.0f,1-t*t),1.4f)-.045f;
            shape.vertex(Vector3f(cos(a)*radius,sin(a)*radius,z),Vector3f(cos(a)*t*.35f,sin(a)*t*.35f,1).normalized(),Vector2f(.5f+.5f*t*cos(a),.5f+.5f*t*sin(a)));
        }
        foreach(j;0..sides) shape.faces~=[first,first+1+j,first+1+(j+1)%sides];
        foreach(r;0..rings-1) foreach(j;0..sides) {
            uint a=first+1+r*sides+j,b=first+1+r*sides+(j+1)%sides;
            shape.faces~=[a,a+sides,b+sides]; shape.faces~=[a,b+sides,b];
        }
    }

    private void box(int material,Vector3f center,Vector3f half) {
        foreach(axis;0..3) foreach(sign;[-1.0f,1.0f]) {
            auto normal=Vector3f(0,0,0); normal[axis]=sign;
            int u=(axis+1)%3,v=(axis+2)%3;
            auto a=center,b=center,c=center,d=center;
            a[axis]+=sign*half[axis]; b[axis]=a[axis]; c[axis]=a[axis]; d[axis]=a[axis];
            a[u]-=half[u]; a[v]-=half[v]; b[u]+=half[u]; b[v]-=half[v];
            c[u]+=half[u]; c[v]+=half[v]; d[u]-=half[u]; d[v]+=half[v];
            if(sign>0) shapes[material].quad(a,b,c,d,normal);
            else shapes[material].quad(d,c,b,a,normal);
        }
    }
    private void parcel(Vector3f p,Vector3f size,int material,float angle) {
        auto part=transform;
        part.offset=transform.point(p); part.rotation=transform.rotation*facingQuaternion(angle);
        foreach(ref shape;shapes) shape.transform=part;
        auto half=size*.5f;
        box(material,Vector3f(0,0,half.z),half);
        box(metal,Vector3f(0,0,size.z+.025f),Vector3f(size.x*.10f,half.y+.035f,.045f));
        box(metal,Vector3f(0,0,size.z+.03f),Vector3f(half.x+.035f,size.y*.10f,.045f));
        foreach(sign;[-1.0f,1.0f]) {
            box(metal,Vector3f(sign*(half.x+.025f),0,half.z),Vector3f(.035f,size.y*.10f,half.z));
            box(metal,Vector3f(0,sign*(half.y+.025f),half.z),Vector3f(size.x*.10f,.035f,half.z));
        }
        bow(Vector3f(0,-.02f,size.z+.25f),Vector3f(0,-1,0),min(size.x,size.y)*.40f);
        if(material==bark) foreach(sign;[-1.0f,1.0f]) foreach(z;[.15f,size.z-.15f])
            shapes[metal].globe(Vector3f(sign*(half.x-.13f),-half.y-.06f,z),.07f,.14f,6,3);
        snowCap(Vector3f(half.x*.50f,half.y*.35f,size.z+.10f),Vector3f(1,0,0),Vector3f(0,1,0),half.x*.50f,half.y*.55f,.025f,.14f);
        foreach(ref shape;shapes) shape.transform=transform;
    }
    private void sack(Vector3f p,float size) {
        auto along=Vector3f(1,0,0),across=Vector3f(0,1,0);
        ellipsoid(bark,p+Vector3f(0,0,size*.72f),along,across,size*.66f,size*.53f,size*.75f,9,5);
        shapes[cloth].tube(p+Vector3f(0,0,size*1.35f),p+Vector3f(.12f,0,size*1.80f),size*.20f,size*.35f,7);
        shapes[metal].ring(p+Vector3f(0,0,size*1.37f),along,across,size*.24f,.055f,14);
        snowCap(p+Vector3f(-size*.26f,0,size*.87f),along,across,size*.48f,size*.42f,size*.25f,.18f);
    }
    void presents() {
        auto places=giftPositions();
        foreach(i,p0;places) if(layout.giftVisible[i]) {
            auto p=p0; p.z=layout.gifts[i]+.03f;
            if(i>=6) { sack(p,i==6?1.3f:1.1f); continue; }
            Vector3f size;
            switch(i) {
                case 0: size=Vector3f(2.5f,2.0f,1.5f); break;
                case 1: size=Vector3f(1.6f,1.7f,2.6f); break;
                case 2: size=Vector3f(3.4f,2.3f,1.5f); break;
                case 3: size=Vector3f(1.4f,1.5f,1.15f); break;
                case 4: size=Vector3f(2.1f,1.7f,1.8f); break;
                default: size=Vector3f(1.5f,1.3f,2.1f); break;
            }
            parcel(p,size,i==2?bark:i%2==0?cloth:tips,(i-2)*.24f);
        }
    }
}

Vector3f[8] giftPositions() {
    return [Vector3f(-2.6f,-3.7f,0),Vector3f(.2f,-4.6f,0),Vector3f(3.2f,-3.4f,0),
        Vector3f(-4.5f,-2.0f,0),Vector3f(4.9f,-1.4f,0),Vector3f(2.4f,-5.5f,0),
        Vector3f(-3.2f,.2f,0),Vector3f(4.0f,.6f,0)];
}

struct GroveRenderers(B) {
    private DecorationRenderer!B[5] renderers;
    private bool[5] initialized;
    private ref DecorationRenderer!B renderer(int family) {
        if(!initialized[family]) {
            auto palette=grovePalette(family);
            renderers[family].setPalette(palette);
            foreach(i;[bark,needles,tips,cloth,snow])
                renderers[family].setTexture(i,B.makeTexture(surfaceTexture(i,palette[i])));
            initialized[family]=true;
        }
        return renderers[family];
    }
    void draw(FestiveGroveModel!B model,Vector3f origin,B.RenderContext rc,float seconds) {
        if(rc.shadowMode) renderer(model.family).drawShadow(model,origin,rc);
        else renderer(model.family).draw(model,origin,rc,seconds);
    }
    void drawGlow(FestiveGroveModel!B model,Vector3f origin,B.RenderContext rc,float seconds) {
        renderer(model.family).drawGlow(model,origin,rc,seconds);
    }
}
