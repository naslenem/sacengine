// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_wind;

import core.time : MonoTime;
import dagon.core.ownership : Owner;
import derelict.opengl;
import sacmap : SacMap;
import std.algorithm : clamp,max,min;
import std.math : sin,cos,sqrt;

// Shared by the settled patterns, existing banks, falling flakes and spindrift.
enum float snowWindX=.86f,snowWindY=.51f;
enum snowWindShader=q{
    const vec2 snowWindDirection=normalize(vec2(0.86,0.51));
};

struct SnowWindState { float travel,speed,gust; }
SnowWindState snowWind(float seconds) {
    float a=.17f*seconds,b=.43f*seconds+1.1f;
    SnowWindState result;
    result.speed=.55f+.25f*sin(a)+.15f*sin(b);
    // Integral of speed: movement remains continuous as a gust rises or fades.
    result.travel=.55f*seconds+.25f/.17f*(1-cos(a))+
        .15f/.43f*(cos(1.1f)-cos(b));
    float t=clamp((result.speed-.17f)/.70f,0.0f,1.0f);
    result.gust=t*t*(3-2*t);
    return result;
}

// R = authored ground height; G = cached exposure, or -1 at missing terrain.
// Exposure describes weathering of the original landscape. Temporary vertical
// spells use the native GPU displacement and never rebuild this texture.
class WindTerrainField : Owner {
    enum side=256;
    GLuint texture;
    size_t builds,maskUploads,pixelBytes;
    double preparationMs=0;
    float minExposure=1,maxExposure=0;
    private Object identity;
    private uint edgeHash=uint.max;
    private float[] pixels,exposure;

    this(Owner owner) { super(owner); }
    ~this() { if(texture) glDeleteTextures(1,&texture); }

    void prepare(B)(SacMap!B map) {
        if(identity is map && edgeHash==map.appliedEdgeChangesHash) return;
        auto start=MonoTime.currTime;
        scope(exit) preparationMs+=(MonoTime.currTime-start).total!"hnsecs"/10000.0;
        bool fresh=identity !is map;
        int x0=side,y0=side,x1=0,y1=0;
        if(fresh) {
            pixels=new float[side*side*2]; exposure=new float[side*side];
            pixels[]=0;exposure[]=.5f;
            minExposure=1;maxExposure=0;
            float height(float x,float y,float fallback) {
                int i=cast(int)x,j=cast(int)y;
                if(x<0 || y<0 || i+1>=map.m || j+1>=map.n) return fallback;
                if(map.baseEdges[j][i] || map.baseEdges[j+1][i] ||
                    map.baseEdges[j][i+1] || map.baseEdges[j+1][i+1]) return fallback;
                float fx=x-i,fy=y-j;
                return (1-fy)*((1-fx)*map.heights[j][i]+fx*map.heights[j][i+1])+
                    fy*((1-fx)*map.heights[j+1][i]+fx*map.heights[j+1][i+1]);
            }
            foreach(j;0..min(map.n,side)) foreach(i;0..min(map.m,side)) {
                float h=map.heights[j][i]; auto p=j*side+i;
                pixels[2*p]=h;
                if(map.baseEdges[j][i]) continue;
                float shelter=0;
                foreach(float radius;[2.0f,4.0f,8.0f]) {
                    float up=height(i-snowWindX*radius,j-snowWindY*radius,h);
                    shelter=max(shelter,(up-h)/(10*radius));
                }
                float ahead=height(i+2*snowWindX,j+2*snowWindY,h);
                float behind=height(i-2*snowWindX,j-2*snowWindY,h);
                float slope=(ahead-behind)/40;
                float ring=(height(i-3,j,h)+height(i+3,j,h)+height(i,j-3,h)+height(i,j+3,h))*.25f;
                float crest=(h-ring)/30;
                float value=clamp(.50f+.80f*slope+.90f*crest-1.25f*max(0.0f,shelter),.02f,.98f);
                exposure[p]=value;
                minExposure=min(minExposure,value);maxExposure=max(maxExposure,value);
            }
            identity=map;++builds;
        }
        foreach(j;0..side) foreach(i;0..side) {
            auto p=j*side+i;
            float value=i<map.m && j<map.n && !map.edges[j][i]?exposure[p]:-1;
            if(fresh || pixels[2*p+1]!=value) {
                pixels[2*p+1]=value;
                x0=min(x0,i);y0=min(y0,j);x1=max(x1,i+1);y1=max(y1,j+1);
            }
        }
        edgeHash=map.appliedEdgeChangesHash;
        if(!fresh && x1<=x0) return;
        GLint active,bound,unpack,rowLength,alignment;
        glGetIntegerv(GL_ACTIVE_TEXTURE,&active);glActiveTexture(GL_TEXTURE9);
        glGetIntegerv(GL_TEXTURE_BINDING_2D,&bound);
        glGetIntegerv(GL_PIXEL_UNPACK_BUFFER_BINDING,&unpack);
        glGetIntegerv(GL_UNPACK_ROW_LENGTH,&rowLength);glGetIntegerv(GL_UNPACK_ALIGNMENT,&alignment);
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER,0);glPixelStorei(GL_UNPACK_ALIGNMENT,1);
        if(!texture)glGenTextures(1,&texture);
        glBindTexture(GL_TEXTURE_2D,texture);
        if(fresh) {
            glPixelStorei(GL_UNPACK_ROW_LENGTH,0);
            glTexImage2D(GL_TEXTURE_2D,0,GL_RG32F,side,side,0,GL_RG,GL_FLOAT,pixels.ptr);
            glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,GL_CLAMP_TO_EDGE);
            glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,GL_CLAMP_TO_EDGE);
            glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MIN_FILTER,GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_MAG_FILTER,GL_LINEAR);
            pixelBytes=pixels.length*float.sizeof;
        } else {
            // One rectangular upload, without recalculating wind exposure.
            glPixelStorei(GL_UNPACK_ROW_LENGTH,side);
            glTexSubImage2D(GL_TEXTURE_2D,0,x0,y0,x1-x0,y1-y0,GL_RG,GL_FLOAT,pixels.ptr+2*(y0*side+x0));
            ++maskUploads;
        }
        glPixelStorei(GL_UNPACK_ROW_LENGTH,rowLength);glPixelStorei(GL_UNPACK_ALIGNMENT,alignment);
        glBindBuffer(GL_PIXEL_UNPACK_BUFFER,unpack);glBindTexture(GL_TEXTURE_2D,bound);glActiveTexture(active);
    }
}
