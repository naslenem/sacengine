// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_spindrift;

import christmas_wind : WindTerrainField,snowWind,snowWindShader;
import dagon.core.ownership : Owner;
import dagon.graphics.materials.generic : GenericMaterial,GLSLMaterialBackend;
import dagon.graphics.rc : RenderingContext;
import derelict.opengl;
import sacmap : SacMap;
import std.algorithm : min,max,clamp;

enum snowDustVertex=q{
    #version 330 core
    uniform mat4 dustView,dustProjection;
    uniform vec3 dustCamera;
    uniform vec2 dustWindState;
    uniform float dustAmount;
    uniform vec2 dustScreen;
    uniform vec3 dustColor;
    uniform vec4 dustLanterns[4];
    uniform sampler2D dustTerrain,dustDisplacement;
    flat out vec3 driftColor;
    flat out float driftAlpha,driftWidth,driftLength,driftTail,driftKind,driftSeed;
    noperspective out vec2 driftQ;
    out vec3 driftFlow;
    out float driftEyeDepth;
    const int GRAINS=48,LAYERS=2,SEGMENTS=10,GRAIN_VERTICES=165888;
    const float GRAIN_ALPHA=0.9500,GRAIN_SIZE=1.0000,PLUME=1.0000,STREAK=0.0900;
    const float TUBE=0.6000,BRIGHT=1.3200,PRESENCE=1.0000;
    const float RIBBON_ALPHA=0.9000,RIBBON_BRIGHT=1.3000,RIBBON_SPEED=7.0000;
    const vec2 corners[6]=vec2[6](vec2(0,-1),vec2(1,-1),vec2(1,1),vec2(0,-1),vec2(1,1),vec2(0,1));
    float hash(vec2 p) {
        vec3 h=fract(vec3(p.xyx)*.1031);h+=dot(h,h.yzx+33.33);
        return fract((h.x+h.y)*h.z);
    }
    float ground(vec2 p,out float valid) {
        vec2 cell=floor(p*.1),f=fract(p*.1);
        ivec2 i=ivec2(cell);
        if(any(lessThan(i,ivec2(0))) || any(greaterThanEqual(i,ivec2(255)))) {valid=0;return 0;}
        vec2 a=texelFetch(dustTerrain,i,0).rg,b=texelFetch(dustTerrain,i+ivec2(1,0),0).rg;
        vec2 c=texelFetch(dustTerrain,i+ivec2(1,1),0).rg,d=texelFetch(dustTerrain,i+ivec2(0,1),0).rg;
        valid=step(0.0,min(min(a.g,b.g),min(c.g,d.g)));
        vec2 uv=cell/256.0;
        vec4 h=vec4(a.r,b.r,c.r,d.r)+vec4(
            textureLod(dustDisplacement,uv,0).r,
            textureLod(dustDisplacement,uv+vec2(1,0)/256.0,0).r,
            textureLod(dustDisplacement,uv+vec2(1,1)/256.0,0).r,
            textureLod(dustDisplacement,uv+vec2(0,1)/256.0,0).r);
        return f.x>=f.y?h.x+(h.y-h.x)*f.x+(h.z-h.y)*f.y:
            h.x+(h.z-h.w)*f.x+(h.w-h.x)*f.y;
    }
    float exposureAt(vec2 p) {
        ivec2 i=ivec2(floor(p*.1));
        if(any(lessThan(i,ivec2(0))) || any(greaterThanEqual(i,ivec2(256)))) return -1.0;
        return texelFetch(dustTerrain,i,0).g;
    }
    void hide() {
        gl_Position=vec4(2,2,2,1);driftQ=vec2(0);driftColor=vec3(0);driftAlpha=0.0;driftFlow=vec3(0);
        driftWidth=1.0;driftLength=0.0;driftTail=1.0;driftKind=0.0;driftSeed=0.0;driftEyeDepth=0.0;
    }
    struct Stream {vec2 origin,lifeCell;float span,strength,plume,s1,s2,s3,s4,seed;};
    bool makeStream(int index,out Stream st) {
        // World-anchored 6x6 cells around a point ahead of the camera.
        vec3 forward=-vec3(dustView[0][2],dustView[1][2],dustView[2][2]);
        float horizontal=length(forward.xy);
        vec2 ahead=horizontal>.05?forward.xy/horizontal:vec2(0);
        vec2 center=dustCamera.xy+ahead*24.0;
        vec2 cell=floor(center/6.0)+vec2(float(index%24-12),float(index/24-12));
        float travel=dustWindState.x,gust=dustWindState.y;
        vec2 dir=snowWindDirection,side=vec2(-dir.y,dir.x);
        st.seed=hash(cell);
        // Each stream breathes in, flows for a while and reappears elsewhere in its cell.
        float lifeClock=travel*.11+st.seed*7.0;
        float lifeIndex=floor(lifeClock),lifePhase=fract(lifeClock);
        st.lifeCell=cell+vec2(lifeIndex*17.13,-lifeIndex*9.71);
        st.s1=hash(st.lifeCell+3.1);st.s2=hash(st.lifeCell+11.7);st.s3=hash(st.lifeCell+29.3);st.s4=hash(st.lifeCell+41.9);
        float life=smoothstep(0.0,.22,lifePhase)*(1.0-smoothstep(.70,1.0,lifePhase));
        st.origin=(cell+vec2(st.s1,st.s2))*6.0;
        st.span=mix(8.0,14.0,st.s3);
        float exposure=exposureAt(st.origin);
        if(exposure<0.0)return false;
        // Exposed crests and windward slopes drift most; sheltered hollows least.
        st.strength=dustAmount*PRESENCE*life*(.45+.55*smoothstep(.30,.80,exposure))*step(.18,st.s4);
        // Gust fronts sweep downwind across the map.
        float band=.5+.5*sin(dot(st.origin,dir)*.045-travel*1.05+.8*sin(dot(st.origin,side)*.031+st.seed*6.0));
        st.strength*=mix(.45,1.0,smoothstep(.35,.95,band))*(.70+.30*gust);
        st.plume=PLUME*smoothstep(.62,.92,exposure);
        return st.strength>=.01;
    }
    float meander(Stream st,float s) {
        float travel=dustWindState.x;
        return mix(.35,1.1,st.s4)*sin(s*.33+st.s1*6.283+travel*.25)+.32*sin(s*.95+st.s2*6.283-travel*1.4);
    }
    float meanderSlope(Stream st,float s) {
        float travel=dustWindState.x;
        return mix(.35,1.1,st.s4)*.33*cos(s*.33+st.s1*6.283+travel*.25)+.304*cos(s*.95+st.s2*6.283-travel*1.4);
    }
    vec3 lanternTint(vec3 color,vec3 p) {
        float warmth=0.0;
        for(int light=0;light<4;++light) {
            vec4 lamp=dustLanterns[light];
            vec3 delta=p-lamp.xyz;
            float influence=max(0.0,1.0-dot(delta,delta)/max(.001,lamp.w*lamp.w));
            warmth=max(warmth,influence*influence*step(.1,lamp.w));
        }
        return mix(color,vec3(1.0,.80,.53)*max(1.0,dot(color,vec3(.3333))),.6*warmth);
    }

    void grain(int particle,int corner) {
        int index=particle/GRAINS,k=particle-index*GRAINS;
        Stream st;
        if(!makeStream(index,st)){hide();return;}
        float travel=dustWindState.x,gust=dustWindState.y;
        vec2 dir=snowWindDirection,side=vec2(-dir.y,dir.x);
        vec2 key=st.lifeCell+vec2(float(k)*3.17,float(k)*1.91);
        float h1=hash(key+5.3),h2=hash(key+12.9),h3=hash(key+21.1),h4=hash(key+33.7),h5=hash(key+47.5),h6=hash(key+59.9);
        float windSpeed=.45+.45*gust;
        float speed=6.5*mix(.8,1.2,h1);
        float u=fract(h2+travel*speed/st.span);
        float s=(u-.5)*st.span;
        float window=smoothstep(0.0,.18,u)*(1.0-smoothstep(.72,1.0,u));
        float spread=TUBE*mix(.10,.32,st.s3)*mix(.35,1.0,h4);
        vec2 xy=st.origin+dir*s+side*(meander(st,s)+(h3-.5)*2.0*spread*(.6+.8*u));
        float valid;
        float z=ground(xy,valid);
        if(valid<.5){hide();return;}
        vec3 velocity=vec3(dir*speed*windSpeed,0);
        // Saltation: grains hop along the surface; a few stay suspended or blow off crests.
        float hopLength=mix(.7,2.0,h4);
        float v=fract(s/hopLength+h5);
        float hop=mix(.03,.22,h6*h6)*(.6+.6*gust);
        float lift=.02+hop*4.0*v*(1.0-v);
        velocity.z=.18*hop*4.0*(1.0-2.0*v)/hopLength*length(velocity.xy);
        lift+=h6*h6*h6*(.25+1.7*st.plume*u)*(.55+.45*gust);
        vec3 head=vec3(xy,z+lift);
        float distanceToCamera=length(head-dustCamera);
        float alpha=st.strength*window*smoothstep(2.5,5.0,distanceToCamera)*(1.0-smoothstep(50.0,66.0,distanceToCamera));
        if(alpha<.003){hide();return;}
        vec4 clipA=dustProjection*(dustView*vec4(head-velocity*STREAK,1)),clipB=dustProjection*(dustView*vec4(head,1));
        if(min(clipA.w,clipB.w)<.2){hide();return;}
        vec2 screenA=(clipA.xy/clipA.w*.5+.5)*dustScreen,screenB=(clipB.xy/clipB.w*.5+.5)*dustScreen;
        vec2 axis=screenB-screenA;
        float pixelsLong=length(axis);
        axis=pixelsLong>.001?axis/pixelsLong:vec2(1,0);
        vec2 across=vec2(-axis.y,axis.x);
        float pixels=GRAIN_SIZE*mix(.020,.042,h2)*dustProjection[1][1]*.5*dustScreen.y/(.5*(clipA.w+clipB.w));
        float width=max(pixels,1.1);
        alpha*=min(1.0,pixels/1.1);
        vec3 color=lanternTint(dustColor*BRIGHT,head);
        float twinkle=.5+.5*sin(travel*(5.0+4.0*h3)+h4*40.0);
        float glint=smoothstep(.93,1.0,twinkle)*step(.55,h5);
        color*=1.0+.55*glint;
        alpha=min(1.0,alpha*GRAIN_ALPHA*mix(.65,1.1,h3)*(1.0+1.2*glint));
        vec2 c=corners[corner];
        float along=c.x*(pixelsLong+2.0*width)-width;
        float offsetAcross=c.y*width*2.0;
        vec2 point=screenA+axis*along+across*offsetAcross;
        vec4 clip=c.x>.5?clipB:clipA;
        gl_Position=vec4((point/dustScreen*2.0-1.0)*clip.w,clip.z,clip.w);
        driftQ=vec2(along,offsetAcross);
        driftLength=pixelsLong;driftWidth=width;driftAlpha=alpha;driftColor=color;
        driftTail=.12;driftKind=0.0;driftSeed=0.0;driftFlow=vec3(0);driftEyeDepth=0.0;
    }

    void ribbon(int quad,int corner) {
        int perStream=LAYERS*SEGMENTS;
        int index=quad/perStream,rest=quad-index*perStream;
        int layer=rest/SEGMENTS,segment=rest-layer*SEGMENTS;
        Stream st;
        if(!makeStream(index,st)){hide();return;}
        float travel=dustWindState.x;
        vec2 dir=snowWindDirection,side=vec2(-dir.y,dir.x);
        vec2 c=corners[corner];
        float a=(float(segment)+c.x)/float(SEGMENTS);
        float s=(a-.5)*st.span;
        vec2 tangent=normalize(dir+side*meanderSlope(st,s));
        vec2 normal=vec2(-tangent.y,tangent.x);
        float layerF=float(layer);
        // Terrain-following flow layer; it widens downstream and the upper layer is broader.
        float halfWidth=mix(.55,1.0,st.s3)*(.55+.9*a)*(1.0+.35*layerF);
        vec2 xy=st.origin+dir*s+side*meander(st,s)+normal*c.y*halfWidth;
        float valid;
        float z=ground(xy,valid);
        float height=mix(.05,.30,layerF/max(1.0,float(LAYERS-1)))+st.plume*a*(.4+.9*layerF);
        vec3 p=vec3(xy,z+height);
        float distanceToCamera=length(p-dustCamera);
        float fade=smoothstep(2.0,6.0,distanceToCamera)*(1.0-smoothstep(52.0,68.0,distanceToCamera));
        float window=smoothstep(0.0,.25,a)*(1.0-smoothstep(.65,1.0,a));
        float alpha=st.strength*fade*window*valid*RIBBON_ALPHA*(layer==0?1.0:.65);
        vec4 eye=dustView*vec4(p,1);
        gl_Position=dustProjection*eye;
        // Streak coordinates: along scrolls downwind, across spans [-1,1].
        driftFlow=vec3(s-travel*RIBBON_SPEED*mix(.85,1.15,st.s2)+st.seed*37.0+layerF*5.3,c.y,alpha);
        driftEyeDepth=-eye.z;
        driftColor=lanternTint(dustColor*RIBBON_BRIGHT,p);
        driftKind=2.0;driftSeed=st.seed+layerF*.37;
        driftQ=vec2(0);driftAlpha=0.0;driftWidth=1.0;driftLength=0.0;driftTail=1.0;
    }

    void main() {
        if(gl_VertexID<GRAIN_VERTICES) grain(gl_VertexID/6,gl_VertexID%6);
        else {int id=gl_VertexID-GRAIN_VERTICES;ribbon(id/6,id%6);}
    }


};

enum snowDustFragment=q{
    #version 330 core
    uniform sampler2D dustScenePosition;
    uniform vec2 dustScreen;
    flat in vec3 driftColor;
    flat in float driftAlpha,driftWidth,driftLength,driftTail,driftKind,driftSeed;
    noperspective in vec2 driftQ;
    in vec3 driftFlow;
    in float driftEyeDepth;
    layout(location=0) out vec4 frag_color;
    layout(location=1) out vec4 frag_luma;
    layout(location=2) out vec4 frag_information;
    float hash(vec2 p) {
        vec3 h=fract(vec3(p.xyx)*.1031);h+=dot(h,h.yzx+33.33);
        return fract((h.x+h.y)*h.z);
    }
    float noise(vec2 p) {
        vec2 i=floor(p),f=fract(p);f=f*f*(3.0-2.0*f);
        return mix(mix(hash(i),hash(i+vec2(1,0)),f.x),mix(hash(i+vec2(0,1)),hash(i+1.0),f.x),f.y);
    }

    void main() {
        float alpha;
        if(driftKind<1.5) {
            float along=clamp(driftQ.x,0.0,driftLength);
            vec2 offset=driftQ-vec2(along,0.0);
            float r=length(offset)/driftWidth;
            alpha=driftAlpha*exp(-2.2*r*r);
            if(driftLength>.001) alpha*=mix(driftTail,1.0,along/driftLength);
        } else {
            // Wind-stretched streaks flowing along the stream, soft broken edges.
            float along=driftFlow.x,across=driftFlow.y;
            float n=.62*noise(vec2(along*.55,across*2.6+driftSeed*11.0))+.38*noise(vec2(along*1.6,across*6.0+driftSeed*5.0));
            float streak=smoothstep(.38,.86,n);
            float edge=1.0-smoothstep(.30,1.0,abs(across));
            alpha=driftFlow.z*streak*edge;
            vec4 surface=texture(dustScenePosition,gl_FragCoord.xy/dustScreen);
            if(surface.w>0.0) alpha*=smoothstep(0.0,.12,-surface.z-driftEyeDepth);
        }
        if(alpha<.003) discard;
        frag_color=vec4(driftColor,alpha);
        frag_luma=vec4(0);frag_information=vec4(0);
    }


};

class ChristmasSpindrift : GLSLMaterialBackend {
    float amount=1;
    // Procedural vertices of the single draw; the vertex shader derives every particle from gl_VertexID.
    int vertexCount=24*24*(48+2*10)*6;
    float[16] lanterns=0;
    private GLuint vao;
    private GLint viewLoc,projectionLoc,cameraLoc,windLoc,amountLoc,terrainLoc,displacementLoc,sceneLoc,screenLoc,colorLoc,lanternsLoc;

    this(Owner owner) {
        super(owner);
        viewLoc=glGetUniformLocation(shaderProgram,"dustView");projectionLoc=glGetUniformLocation(shaderProgram,"dustProjection");
        cameraLoc=glGetUniformLocation(shaderProgram,"dustCamera");windLoc=glGetUniformLocation(shaderProgram,"dustWindState");
        amountLoc=glGetUniformLocation(shaderProgram,"dustAmount");terrainLoc=glGetUniformLocation(shaderProgram,"dustTerrain");
        displacementLoc=glGetUniformLocation(shaderProgram,"dustDisplacement");sceneLoc=glGetUniformLocation(shaderProgram,"dustScenePosition");
        screenLoc=glGetUniformLocation(shaderProgram,"dustScreen");colorLoc=glGetUniformLocation(shaderProgram,"dustColor");
        lanternsLoc=glGetUniformLocation(shaderProgram,"dustLanterns[0]");
        glGenVertexArrays(1,&vao);
    }
    ~this() {if(vao)glDeleteVertexArrays(1,&vao);}
    override string vertexShaderSrc() {
        import std.string : replace;
        return snowDustVertex.replace("uniform mat4 dustView",snowWindShader~"\nuniform mat4 dustView")~"\0";
    }
    override string fragmentShaderSrc() {return snowDustFragment~"\0";}
    override void bind(GenericMaterial material,RenderingContext* rc) {}
    override void unbind(GenericMaterial material,RenderingContext* rc) {}

    void draw(B)(SacMap!B map,RenderingContext* rc,float seconds,WindTerrainField field,
        GLuint displacement,GLuint scenePosition,int width,int height) {
        if(rc.shadowMode || amount<=0)return;
        field.prepare(map);
        auto wind=snowWind(seconds);
        GLint program,active,oldVAO;
        glGetIntegerv(GL_CURRENT_PROGRAM,&program);glGetIntegerv(GL_ACTIVE_TEXTURE,&active);
        glGetIntegerv(GL_VERTEX_ARRAY_BINDING,&oldVAO);
        GLint[3] bindings;
        foreach(i;0..3) {glActiveTexture(GL_TEXTURE0+cast(GLenum)i);glGetIntegerv(GL_TEXTURE_BINDING_2D,&bindings[i]);}
        glUseProgram(shaderProgram);
        glUniformMatrix4fv(viewLoc,1,GL_FALSE,rc.viewMatrix.arrayof.ptr);
        glUniformMatrix4fv(projectionLoc,1,GL_FALSE,rc.projectionMatrix.arrayof.ptr);
        glUniform3fv(cameraLoc,1,rc.cameraPosition.arrayof.ptr);
        glUniform2f(windLoc,wind.travel,wind.gust);glUniform1f(amountLoc,amount);
        glUniform1i(terrainLoc,0);glUniform1i(displacementLoc,1);glUniform1i(sceneLoc,2);
        glUniform2f(screenLoc,cast(float)width,cast(float)height);
        float energy=clamp((rc.environment.ambientConstant.r+rc.environment.ambientConstant.g+rc.environment.ambientConstant.b)/3+
            .14f*rc.environment.sunEnergy,.32f,1.4f);
        glUniform3f(colorLoc,.74f*energy,.82f*energy,.89f*energy);
        if(lanternsLoc>=0)glUniform4fv(lanternsLoc,4,lanterns.ptr);
        glActiveTexture(GL_TEXTURE0);glBindTexture(GL_TEXTURE_2D,field.texture);
        glActiveTexture(GL_TEXTURE1);glBindTexture(GL_TEXTURE_2D,displacement);
        glActiveTexture(GL_TEXTURE2);glBindTexture(GL_TEXTURE_2D,scenePosition);
        GLboolean depthWrite,depthTest,cull,blend;
        GLboolean[4][2] masks;
        GLint[4] factors;
        enum GLenum[4] parameters=[GL_BLEND_SRC_RGB,GL_BLEND_DST_RGB,GL_BLEND_SRC_ALPHA,GL_BLEND_DST_ALPHA];
        foreach(i,p;parameters) {if(glBlendFunci)glGetIntegeri_v(p,0,&factors[i]);else glGetIntegerv(p,&factors[i]);}
        foreach(i;0..2)glGetBooleani_v(GL_COLOR_WRITEMASK,i+1,masks[i].ptr);
        glGetBooleanv(GL_DEPTH_WRITEMASK,&depthWrite);depthTest=glIsEnabled(GL_DEPTH_TEST);
        cull=glIsEnabled(GL_CULL_FACE);blend=glIsEnabledi(GL_BLEND,0);
        glEnable(GL_DEPTH_TEST);glDepthMask(GL_FALSE);glDisable(GL_CULL_FACE);glEnablei(GL_BLEND,0);
        if(glBlendFunci)glBlendFunci(0,GL_SRC_ALPHA,GL_ONE_MINUS_SRC_ALPHA);else glBlendFunc(GL_SRC_ALPHA,GL_ONE_MINUS_SRC_ALPHA);
        glColorMaski(1,GL_FALSE,GL_FALSE,GL_FALSE,GL_FALSE);glColorMaski(2,GL_FALSE,GL_FALSE,GL_FALSE,GL_FALSE);
        glBindVertexArray(vao);glDrawArrays(GL_TRIANGLES,0,vertexCount);glBindVertexArray(oldVAO);
        foreach(i,mask;masks)glColorMaski(cast(GLuint)i+1,mask[0],mask[1],mask[2],mask[3]);
        glDepthMask(depthWrite);if(!depthTest)glDisable(GL_DEPTH_TEST);if(cull)glEnable(GL_CULL_FACE);
        if(!blend)glDisablei(GL_BLEND,0);
        if(glBlendFuncSeparatei)glBlendFuncSeparatei(0,factors[0],factors[1],factors[2],factors[3]);
        else glBlendFuncSeparate(factors[0],factors[1],factors[2],factors[3]);
        foreach(i,bound;bindings) {glActiveTexture(GL_TEXTURE0+cast(GLenum)i);glBindTexture(GL_TEXTURE_2D,bound);}
        glActiveTexture(active);glUseProgram(program);
    }
}
