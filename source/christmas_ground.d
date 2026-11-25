// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_ground;

import derelict.opengl;
import dagon.core.ownership : Owner;
import levl : Tileset;
import nttData : landFolders;
import sacmap : SacMap;
import std.algorithm : min,max,clamp;
import std.format : format;
import std.math : exp,isFinite;
import std.path : buildPath;
import util : fileExists,readFile,parseLE;

// This entire cache is renderer-owned. MAPG/MAPT data is read without changing
// the map, its scar log, navigation, or simulation random numbers.
class WinterGroundProfiles : Owner {
    GLuint texture;
    int realm=-1;
    size_t groupCount,transitionCount;
    private Object mapIdentity;

    this(Owner owner) { super(owner); }
    ~this() { if(texture) glDeleteTextures(1,&texture); }

    private struct Group {
        bool valid,join;
        int a,b,kind;
        ubyte[] tiles;
        float[256] score=0;
    }

    private static int kind(Tileset realm,int group) {
        // Powder, packed snow, granular crust, frozen glaze. Curated from the
        // native terrain atlases, rather than guessed from the player's god.
        static immutable int[][] families=[
            [2,0,2,1,1,0],
            [2,2,1,0,1,1,0,0,0],
            [1,1,2,0,3,2],
            [1,1,0,2,0,1,2],
            [0,1,3,2,0,1,3],
            [0,1,2,2,1,2,1,2,2]
        ];
        auto r=cast(int)realm;
        return r>=0 && r<families.length && group>=0 && group<families[r].length?families[r][group]:0;
    }

    void prepare(B)(SacMap!B map) {
        if(texture && realm==cast(int)map.tileset && mapIdentity is map) return;
        auto groups=new Group[256];
        auto palette=map.scarTerrain.palette;
        auto source=map.scarTerrain.tilePixels;
        auto present=map.scarTerrain.hasTile;
        auto folder=landFolders[map.tileset];
        groupCount=transitionCount=0;
        foreach(i;0..256) {
            auto path=buildPath(folder,format("MG%02d.MAPG",i));
            if(!fileExists(path)) continue; // Ethereal has gaps between groups.
            auto data=readFile(path);
            if(data.length!=60) continue;
            ref g=groups[i];
            g.valid=true; g.join=data[32]==1;
            g.a=cast(int)parseLE(data[0..4]); g.b=cast(int)parseLE(data[4..8]);
            g.kind=kind(map.tileset,i);
            g.tiles=data[34..34+min(data[33],14)].dup;
            ++groupCount; if(g.join) ++transitionCount;
        }
        // Palette likelihoods retain the artist's actual transition masks,
        // including the special paths painted inside Persephone's grass tiles.
        auto kernel=new float[256*256];
        foreach(p;0..256) foreach(q;0..256) {
            float distance=0;
            foreach(c;0..3) { float d=float(palette[p][c])-palette[q][c]; distance+=d*d; }
            kernel[p*256+q]=cast(float)exp(-distance/800.0f);
        }
        foreach(ref g;groups) if(g.valid) {
            uint[256] histogram=0; bool[256] seen=false; uint total;
            foreach(tile;g.tiles) if(present[tile] && !seen[tile]) {
                seen[tile]=true;
                foreach(pixel;source[tile*4096..(tile+1)*4096]) { ++histogram[pixel]; ++total; }
            }
            foreach(p;0..256) foreach(q;0..256)
                if(histogram[q]) g.score[p]+=kernel[p*256+q]*(float(histogram[q])/max(1u,total));
        }
        // Four samples per original cell retain authored paths and transitions.
        // A world-space mask also softens adjacent base tiles that the original
        // map joins directly, without an explicit transition texture.
        enum samples=4,side=256*samples;
        auto tiles=new ubyte[256*samples*samples*4];
        foreach(tile;0..256) {
            int owner=-1;
            foreach(i,ref g;groups) if(g.valid) foreach(t;g.tiles) if(t==tile) owner=cast(int)i;
            int first=owner<0?0:groups[owner].kind,second=first;
            Group* a,b;
            if(owner>=0 && groups[owner].join) {
                auto ai=groups[owner].a,bi=groups[owner].b;
                if(ai>=0 && ai<groups.length && bi>=0 && bi<groups.length && groups[ai].valid && groups[bi].valid) {
                    a=&groups[ai]; b=&groups[bi]; first=a.kind; second=b.kind;
                }
            }
            if(map.tileset==Tileset.persephone && owner==7) {
                a=&groups[3]; b=&groups[5]; first=a.kind; second=b.kind;
            }
            if(map.tileset==Tileset.stratos && tile==55) first=second=3;
            auto weight=new float[4096];
            foreach(i;0..4096) {
                auto p=source[tile*4096+i];
                float w=1;
                if(a && b && first!=second) {
                    assert(isFinite(a.score[p]) && isFinite(b.score[p]),"Non-finite ground profile likelihood");
                    auto sum=a.score[p]+b.score[p];
                    w=sum>1e-20f?a.score[p]/sum:.5f;
                    w=w*w*(3-2*w);
                }
                assert(w>=0 && w<=1,"Invalid ground profile weight");
                weight[i]=w;
            }
            if(a && b && first!=second) {
                auto horizontal=new float[4096];
                foreach(y;0..64) foreach(x;0..64)
                    horizontal[y*64+x]=(weight[y*64+max(0,x-1)]+2*weight[y*64+x]+weight[y*64+min(63,x+1)])*.25f;
                foreach(y;0..64) foreach(x;0..64)
                    weight[y*64+x]=(horizontal[max(0,y-1)*64+x]+2*horizontal[y*64+x]+horizontal[min(63,y+1)*64+x])*.25f;
            }
            foreach(y;0..samples) foreach(x;0..samples) {
                float average=0;
                foreach(py;y*16..(y+1)*16) foreach(px;x*16..(x+1)*16)
                    average+=weight[py*64+px]/256.0f;
                float[4] channels=0;
                channels[first]+=average; channels[second]+=1-average;
                foreach(c;0..4) tiles[(tile*samples*samples+y*samples+x)*4+c]=cast(ubyte)clamp(channels[c]*255+.5f,0.0f,255.0f);
            }
        }
        auto pixels=new ubyte[side*side*4];
        foreach(y;0..256) foreach(x;0..256) foreach(sy;0..samples) foreach(sx;0..samples) {
            auto tile=map.tiles[y][x];
            auto from=(tile*samples*samples+sy*samples+sx)*4;
            auto to=((y*samples+sy)*side+x*samples+sx)*4;
            pixels[to..to+4]=tiles[from..from+4];
        }
        auto temporary=new ubyte[pixels.length];
        foreach(axis;0..2) {
            foreach(y;0..side) foreach(x;0..side) foreach(c;0..4) {
                auto center=(y*side+x)*4+c;
                auto before=axis?(max(0,y-1)*side+x)*4+c:(y*side+max(0,x-1))*4+c;
                auto after=axis?(min(side-1,y+1)*side+x)*4+c:(y*side+min(side-1,x+1))*4+c;
                temporary[center]=cast(ubyte)((pixels[before]+2*pixels[center]+pixels[after]+2)/4);
            }
            auto swap=pixels; pixels=temporary; temporary=swap;
        }
        GLint oldActive,oldAlignment,oldUnpack;
        glGetIntegerv(GL_ACTIVE_TEXTURE,&oldActive);
        glGetIntegerv(GL_UNPACK_ALIGNMENT,&oldAlignment);
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING,&oldUnpack);
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER,0);
        glActiveTexture(GL_TEXTURE7);
        if(!texture) glGenTextures(1,&texture);
        glBindTexture(GL_TEXTURE_2D,texture); glPixelStorei(GL_UNPACK_ALIGNMENT,1);
        glTexImage2D(GL_TEXTURE_2D,0,GL_RGBA8,side,side,0,GL_RGBA,GL_UNSIGNED_BYTE,pixels.ptr);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR_MIPMAP_LINEAR);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
        glGenerateMipmap(GL_TEXTURE_2D);
        glPixelStorei(GL_UNPACK_ALIGNMENT,oldAlignment);
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER,oldUnpack);
        glActiveTexture(oldActive);
        realm=cast(int)map.tileset;
        mapIdentity=map;
    }
}

// BEGIN WINTER GROUND MATERIAL
enum winterGroundMaterial = q{
    uniform sampler2D winterProfiles;
    uniform sampler2D winterOriginalTile;
    uniform int winterTile;
    uniform int winterRealm;
    uniform int winterScarred;
    uniform float winterRichness;
    uniform float winterWindStrength;
    uniform float winterTintStrength;
    uniform sampler2D winterTerrainField;
    uniform float winterTerrainWind;
    uniform float winterCozy;
    uniform float winterCozyGlow;
    uniform int winterGlowCount;
    uniform vec4 winterGlowLanterns[4];

    struct WinterGroundSample { vec3 color; vec3 normal; vec3 glow; float roughness; };

    WinterGroundSample winterGroundSample(vec3 p,vec3 wn,vec3 originalNormal,
                                          vec2 uv,vec3 mapColor,vec3 diffuse) {
        float substrate=dot(mapColor,vec3(0.2126,0.7152,0.0722));
        WinterGroundSample result;
        result.color=winterGroundTint(p)*mix(0.90,1.0,substrate);
        result.normal=normalize(mix(originalNormal,normalize(eyeNormal),0.88));
        result.roughness=0.96;
        result.glow=vec3(0);
        if(winterRichness<=0.0) return result;
        // Ripples, fine noise and the original tile texture are top-down (XY)
        // patterns. On steep slopes they stretch into long stripes down the
        // fall line, so they fade with steepness; flat ground keeps full detail.
        float level=smoothstep(0.86,0.98,wn.z);
        float ripple=0.00*level;
        float detail=mix(0.35,1.0,level);

        vec4 family=vec4(1,0,0,0);
        vec3 original=vec3(0.5);
        if(winterTile>=0) {
            family=texture(winterProfiles,coord).rgba;
            family/=max(dot(family,vec4(1)),0.0001);
            original=texture(winterOriginalTile,uv).rgb;
        }
        float exposed=0.0,sheltered=0.0;
        if(winterTerrainWind>0.0 && winterTile>=0) {
            float field=texture(winterTerrainField,(p.xy*.1+vec2(.5))/256.0).g;
            float exposure=field>=0.0?field:.5;
            exposed=smoothstep(.48,.85,exposure)*winterTerrainWind;
            sheltered=(1.0-smoothstep(.12,.48,exposure))*winterTerrainWind;
            family=mix(family,vec4(0,.48,.42,.10),clamp(.70*exposed,0.0,.82));
            family=mix(family,vec4(1,0,0,0),clamp(.60*sheltered,0.0,.82));
        }
        float broad=winterNoise(p.xy*0.035+vec2(17,41));
        float medium=winterNoise(p.xy*0.43+vec2(8,23));
        float grain=winterNoise(p.xy*8.0+p.z);
        vec2 wind=snowWindDirection;
        vec2 bandAxis=winterTerrainWind>0.0?vec2(-wind.y,wind.x):wind;
        float phase=dot(p.xy,bandAxis)*0.62+3.0*broad;
        float bands=pow(0.5+0.5*sin(phase),3.0);

        // Readable from the gameplay camera, with the same white snow cover.
        const float materialAccent=1.0;
        vec3 powder=mix(vec3(0.80,0.86,0.92),vec3(0.86,0.90,0.95),materialAccent);
        vec3 packedSnow=mix(vec3(0.66,0.74,0.82),vec3(0.59,0.69,0.80),materialAccent);
        vec3 crust=mix(vec3(0.73,0.80,0.87),vec3(0.71,0.79,0.88),materialAccent);
        vec3 ice=mix(vec3(0.62,0.77,0.87),vec3(0.55,0.73,0.87),materialAccent);
        vec3 color=family.x*powder+family.y*packedSnow+family.z*crust+family.w*ice;
        vec3 softColor=family.x*vec3(.98,.97,.93)+family.y*vec3(.75,.82,.88)
            +family.z*vec3(.85,.88,.92)+family.w*vec3(.67,.84,.94);
        color=mix(color,softColor,.85*winterCozy);
        if(winterRealm==2) color*=vec3(0.96,0.97,0.98);
        if(winterRealm==3) color*=vec3(1.025,1.005,0.98);
        if(winterRealm==4) color*=vec3(0.98,1.01,1.025);
        if(winterRealm==5) color*=vec3(0.94,0.96,0.98);

        float nativeForm=0.0;
        if(winterTile>=0) nativeForm=dot(textureLod(winterOriginalTile,uv,1.5).rgb,vec3(0.2126,0.7152,0.0722))-0.5;
        float formStrength=dot(family,vec4(0.08,0.14,0.27,0.10));
        float variation=0.94+(0.075*medium+0.025*grain+formStrength*nativeForm)*detail;
        variation+=materialAccent*(0.12*(broad-0.5)+0.035*(medium-0.5)*detail);
        variation+=winterWindStrength*(0.06*(broad-0.5)+0.055*(bands-0.35)*ripple)*(0.5+0.5*family.x);
        variation+=(.080*exposed-.025*sheltered)*(broad-.35);
        variation+=(.13*exposed+.025*sheltered)*(bands-.35)*ripple;
        variation=mix(variation,1.0,.24*winterCozy);
        vec3 chroma=clamp(mapColor/max(substrate,0.16),vec3(0.55),vec3(1.5));
        color*=variation*mix(0.90,1.0,substrate)*mix(vec3(1),chroma,winterTintStrength);

        vec2 micro=p.xy*1.7;
        vec2 gradient=detail*(0.10+0.06*materialAccent)*vec2(
            winterNoise(micro+vec2(.07,0))-winterNoise(micro-vec2(.07,0)),
            winterNoise(micro+vec2(0,.07))-winterNoise(micro-vec2(0,.07)));
        gradient+=winterWindStrength*bandAxis*((0.028+0.010*materialAccent)*cos(phase))*(family.x+0.45*family.z)*
            (1.0+2.0*exposed-.35*sheltered)*ripple;
        gradient*=1.0-.24*winterCozy;
        vec3 slope=vec3(gradient,0); slope-=wn*dot(slope,wn);
        vec3 snowNormal=normalize(transpose(mat3(winterInvView))*normalize(wn-slope));
        float nativeDetail=dot(family,vec4(0.025,0.08,0.20,0.025));
        nativeDetail*=(1.0-.30*winterCozy)*detail;
        vec3 normal=normalize(mix(snowNormal,originalNormal,nativeDetail));
        float roughness=clamp(dot(family,vec4(0.97,0.81,0.88,0.49))
            +materialAccent*dot(family,vec4(0.0,-0.09,-0.04,-0.12))
            +0.025*(grain-0.5)-.07*exposed+.025*sheltered,0.32,0.99);
        roughness=mix(roughness,dot(family,vec4(.94,.84,.89,.57)),.55*winterCozy);
        // World-anchored crystals use the grain already evaluated above.
        // Fade their fine detail before it becomes smaller than a pixel.
        vec2 footprint=fwidth(p.xy)*8.0;
        float crystals=smoothstep(.73,.88,grain)*(1.0-smoothstep(.60,1.40,max(footprint.x,footprint.y)));
        roughness=mix(roughness,.26,.75*crystals*winterCozy);
        vec3 eyeDirection=normalize(-eyePosition);
        float grazing=1.0-max(0.0,dot(normal,eyeDirection));
        color+=winterCozy*grazing*grazing*grazing*vec3(.025,.035,.05);

        // Soft reflected warmth on snow, anchored to four visible lanterns.
        // Their inverse squared reach is prepared once on the CPU. No extra
        // light volumes, depth reads, textures or renderer pass are required.
        float warmth=0.0;
        if(winterCozyGlow>0.0 && winterGlowCount>0) {
            for(int light=0;light<4;++light) {
                if(light>=winterGlowCount)break;
                vec4 lamp=winterGlowLanterns[light];
                vec3 delta=p-lamp.xyz;
                float influence=max(0.0,1.0-dot(delta,delta)*lamp.w);
                warmth+=influence*influence;
            }
            warmth=min(.85,.45*warmth)*winterCozyGlow;
            color=mix(color,color*vec3(1.04,.96,.81),.50*warmth);
        }

        if(winterScarred!=0 && winterTile>=0) {
            vec3 delta=abs(diffuse-original);
            float mark=smoothstep(0.015,0.20,max(delta.r,max(delta.g,delta.b)));
            color=mix(color,clamp(diffuse*mapColor,0.0,1.0),mark);
            roughness=mix(roughness,0.72,mark);
            warmth*=1.0-mark;
        }
        result.color=mix(result.color,color,winterRichness);
        result.normal=normalize(mix(result.normal,normal,winterRichness));
        result.roughness=mix(result.roughness,roughness,winterRichness);
        result.glow=warmth*vec3(.45,.30,.13)*winterRichness;
        return result;
    }

};
// END WINTER GROUND MATERIAL
