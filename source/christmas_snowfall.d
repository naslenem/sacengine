// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_snowfall;

// Falling snow for the local winter theme. Renderer only: no game objects,
// simulation random numbers, network data or picking are touched. One draw
// call; every flake is derived from gl_VertexID, so there is no buffer and no
// CPU work per flake.
import christmas_cozy : cozyWinterLook;
import christmas_wind : snowWind,snowWindX,snowWindY;
import dagon.core.ownership : Owner;
import dagon.graphics.materials.generic : GenericMaterial,GLSLMaterialBackend;
import dagon.graphics.rc : RenderingContext;
import derelict.opengl;
import dlib.image.color : Color4f;
import std.format : format;

struct SnowfallStyle {
    string label;                    // shown for two seconds after F9 (HUD font: ASCII only)
    int near,mid,total;              // flakes in the near, middle and far volume (far = total-near-mid)
    float depthOfField;              // blur of flakes away from the focus, pixels at 800 px height
    float stretch;                   // motion streak, fraction of 1/45 s
    float nearAlpha;                 // opacity cap of the near volume
    float guard;                     // opacity of large flakes in the middle of the screen
    float swirlGust=0.6f;            // how much gusts widen the swirl
    float focus=9.0f,contrast=2.2f,scatter=0.5f,lamp=1.0f,tumble=0.8f,ambient=1.0f,farAlpha=1.0f;
    bool softLanding=true;
}

// From light to dense. F9 cycles: classic snowfall, then these in order.
immutable SnowfallStyle[4] snowfallStyles=[
    SnowfallStyle("opad: pol delikatnego",48,768,1664,1.6f,0.0f,0.40f,0.35f),
    SnowfallStyle("opad: delikatny",96,1536,3328,1.6f,0.0f,0.45f,0.45f),
    SnowfallStyle("opad: pelny",160,2304,4608,2.2f,0.6f,0.55f,0.50f),
    SnowfallStyle("opad: sniezyca",256,3328,6144,3.2f,1.0f,0.60f,0.55f,0.9f),
];

private string defines(const SnowfallStyle s) {
    return format("#version 330 core\n#define NEAR_COUNT %d\n#define MID_COUNT %d\n#define DOF %.4f\n#define STRETCH %.4f\n"~
        "#define NEAR_ALPHA %.4f\n#define GUARD %.4f\n#define SWIRL_GUST %.4f\n#define FOCUS %.4f\n#define CONTRAST %.4f\n"~
        "#define SCATTER_GAIN %.4f\n#define LAMP_GAIN %.4f\n#define TUMBLE %.4f\n#define AMBIENT_GAIN %.4f\n#define FAR_ALPHA %.4f\n"~
        "#define SOFT_LANDING %d\n",
        s.near,s.mid,s.depthOfField,s.stretch,s.nearAlpha,s.guard,s.swirlGust,s.focus,s.contrast,
        s.scatter,s.lamp,s.tumble,s.ambient,s.farAlpha,s.softLanding?1:0);
}

private enum snowfallVertex=q{
// Snowfall v2. One draw, no buffers: every flake is derived from gl_VertexID.
// Knobs (#define) come from SnowfallStyle.
uniform mat4 winterView, winterProjection;
uniform vec3 winterCamera;
uniform float winterTime;
uniform vec2 winterWindOffset;
uniform float winterWindGust, winterWindSpeed;
uniform float winterCozyFlakes;
uniform vec4 winterLanterns[4];
uniform vec3 winterFlakeTint;
uniform vec2 winterScreen;
uniform vec3 winterAmbient, winterSun, winterSunDirection;
out vec2 flakeUV;
flat out vec4 flakeLook;   // rgb = colour, a = opacity
flat out vec2 flakeShape;  // x = depth-of-field blur, y = small (pixel-sized) flake
out float flakeDepth;

const vec2 windDirection = normalize(vec2(0.86, 0.51));

float hash(float n) { return fract(sin(n*127.1 + 311.7)*43758.5453); }

void main() {
    int i = gl_VertexID/6, corner = gl_VertexID%6;
    const vec2 corners[6] = vec2[6](vec2(-1,-1),vec2(1,-1),vec2(1,1),
                                   vec2(-1,-1),vec2(1,1),vec2(-1,1));
    float seed = float(i) + 1.0;

    // Three nested volumes placed in front of the camera. Positions wrap in
    // world space, so turning the view never drags flakes along; a flake
    // crossing a face of its volume is faded out before it jumps.
    // Edge fades are wide enough that a 90 degree/s camera turn changes no
    // flake's opacity by more than about 0.15 per frame.
    vec3 span; float ahead, lift, sizeScale, layerAlpha, fade;
    if (i < NEAR_COUNT) { span = vec3(14.0,14.0,10.0); ahead = 6.0; lift = -1.0; sizeScale = 1.25; layerAlpha = NEAR_ALPHA; fade = 0.78; }
    else if (i < NEAR_COUNT + MID_COUNT) { span = vec3(36.0,36.0,18.0); ahead = 17.0; lift = 1.0; sizeScale = 1.0; layerAlpha = 1.0; fade = 0.70; }
    else { span = vec3(84.0,84.0,34.0); ahead = 26.0; lift = 5.0; sizeScale = 1.0; layerAlpha = FAR_ALPHA; fade = 0.70; }
    vec2 look = -vec2(winterView[0][2], winterView[1][2]);
    float lookLength = length(look);
    look = lookLength > 1e-3 ? look/lookLength : vec2(0.0, 1.0);
    vec3 center = winterCamera + vec3(look*ahead, lift);

    vec3 anchor = vec3(hash(seed), hash(seed + 811.0), hash(seed + 231.0))*span;
    float h1 = hash(seed + 49.0), h2 = hash(seed + 17.0), h3 = hash(seed + 93.0);
    float h4 = hash(seed + 173.0), h5 = hash(seed + 311.0), h6 = hash(seed + 457.0);

    // Own rhythm for every flake: fall speed, share of the wind, a slow
    // helix and a small bob. Gusts widen the swirl. All continuous in time.
    float t = winterTime;
    float fall = mix(0.80, 1.55, h1)*(1.0 - 0.15*winterCozyFlakes);
    float windShare = mix(0.75, 1.25, h5);
    float omega = mix(1.1, 2.4, h3), phase = 6.2832*h6;
    float amplitude = mix(0.10, 0.42, h4)*(1.0 + SWIRL_GUST*winterWindGust);
    float angle = omega*t + phase;
    vec2 swirl = amplitude*vec2(cos(angle), sin(angle));
    float bob = 0.07*sin(2.0*angle + phase);
    vec3 drift = vec3(winterWindOffset*windShare + swirl, -fall*t + bob);
    vec3 p = mod(anchor + drift - center + span*0.5, span) + center - span*0.5;

    vec3 q = abs(p - center)/(span*0.5);
    float edge = (1.0 - smoothstep(fade, 1.0, q.x))*(1.0 - smoothstep(fade, 1.0, q.y))
               * (1.0 - smoothstep(0.70, 1.0, q.z));

    vec4 eye = winterView*vec4(p, 1.0);
    float depth = -eye.z;
    float range = length(p - winterCamera);
    float alpha = layerAlpha*mix(0.60, 0.95, hash(seed + 613.0))*edge
                * smoothstep(0.9, 2.2, depth)
                * (1.0 - smoothstep(46.0, 62.0, range));

    // Size in pixels with a shallow depth of field. Blur spreads the same
    // light over a larger disc; sub-pixel flakes get dimmer, never smaller,
    // so distant snow stops sparkling on and off.
    float scale = winterScreen.y/800.0;
    float pixelsPerUnit = winterProjection[1][1]*0.5*winterScreen.y/max(depth, 0.2);
    float radius = mix(0.030, 0.072, h2*h2)*sizeScale;
    float physical = radius*pixelsPerUnit;
    float coc = min(DOF*scale*abs(1.0 - FOCUS/max(depth, 0.3)), 36.0*scale);
    float blurred = sqrt(physical*physical + coc*coc);
    float shown = max(blurred, 0.8);
    alpha *= (physical*physical)/(shown*shown);
    float quad = 1.5*shown;

    // Keep large foreground flakes from covering the middle of the screen.
    vec4 clip = winterProjection*eye;
    vec2 ndc = clip.xy/max(clip.w, 1e-3);
    float big = smoothstep(7.0*scale, 24.0*scale, blurred);
    alpha *= mix(1.0, mix(GUARD, 1.0, smoothstep(0.12, 0.60, length(ndc*vec2(1.0, 1.25)))), big);

    // Light: what flat sunlit snow receives on this map, times a fixed
    // contrast, so flakes read alike on bright and dark maps (the exposure
    // follows the scene). Brighter toward the sun: thin ice scatters forward.
    // Lamps add their warm glow.
    vec3 view = normalize(p - winterCamera);
    float toward = max(dot(view, winterSunDirection), 0.0);
    toward *= toward; toward *= toward; toward *= toward;
    vec3 snowLight = AMBIENT_GAIN*winterAmbient + winterSun*(0.3183*max(winterSunDirection.z, 0.0));
    vec3 light = CONTRAST*snowLight + SCATTER_GAIN*toward*winterSun;
    float warmth = 0.0;
    for (int k = 0; k < 4; ++k) {
        vec4 lamp = winterLanterns[k];
        vec3 delta = p - lamp.xyz;
        float influence = max(0.0, 1.0 - dot(delta, delta)/max(0.001, lamp.w*lamp.w));
        warmth = max(warmth, influence*influence*step(0.1, lamp.w));
    }
    vec3 colour = winterFlakeTint*light + vec3(1.0, 0.80, 0.53)*(LAMP_GAIN*warmth*winterCozyFlakes);

    // Quad in pixels: slow tumble (flat flakes turning edge-on), then a short
    // streak along the on-screen motion.
    vec2 offset = corners[corner]*quad;
    float soft = clamp(coc/max(blurred, 1e-3), 0.0, 1.0);
    float tumble = TUMBLE*(1.0 - soft)*smoothstep(3.0*scale, 8.0*scale, physical);
    float spin = 6.2832*h3 + t*mix(-0.6, 0.6, h1);
    vec2 a = vec2(cos(spin), sin(spin)), b = vec2(-a.y, a.x);
    float squash = mix(1.0, mix(0.45, 1.0, abs(cos(0.8*angle))), tumble);
    offset = a*dot(offset, a)*squash + b*dot(offset, b);
    vec3 velocity = vec3(windDirection*winterWindSpeed*windShare
                       + amplitude*omega*vec2(-sin(angle), cos(angle)), -fall);
    vec2 streak = (mat3(winterView)*velocity).xy*pixelsPerUnit*(STRETCH/45.0);
    float streakLength = length(streak);
    if (streakLength > 0.3) {
        vec2 along = streak/streakLength;
        offset += along*dot(corners[corner], along)*0.5*streakLength;
        alpha *= quad/(quad + 0.5*streakLength);
    }

    flakeUV = corners[corner];
    flakeLook = vec4(colour, min(alpha, 1.0));
    flakeShape = vec2(soft, 1.0 - smoothstep(1.2, 3.0, shown));
    flakeDepth = depth;
    eye.xy += offset/pixelsPerUnit;
    gl_Position = alpha < 0.003 ? vec4(2.0, 2.0, 2.0, 1.0) : winterProjection*eye;
}
};

private enum snowfallFragment=q{
uniform sampler2D winterScenePosition;
uniform vec2 winterScreen;
in vec2 flakeUV;
flat in vec4 flakeLook;
flat in vec2 flakeShape;
in float flakeDepth;
layout(location=0) out vec4 frag_color;
layout(location=1) out vec4 frag_luma;
layout(location=2) out vec4 frag_information;
void main() {
    float r = length(flakeUV);
    if (r > 1.0) discard;
    // Crisp flake: bright core with a faint halo. Out of focus: soft flat disc.
    // Pixel-sized: smooth dot.
    float crisp = max(1.0 - smoothstep(0.30, 0.62, r), 0.30*(1.0 - r)*(1.0 - r));
    float blurred = 1.0 - smoothstep(0.55, 1.0, r);
    float point = exp(-3.2*r*r)*(1.0 - r*r);
    float alpha = mix(mix(crisp, blurred, flakeShape.x), point, flakeShape.y)*flakeLook.a;
    if (SOFT_LANDING != 0) {
        // Fade where the flake meets the ground or a wall instead of a hard cut.
        vec4 surface = texture(winterScenePosition, gl_FragCoord.xy/winterScreen);
        if (surface.w > 0.0) alpha *= smoothstep(0.0, 0.30, -surface.z - flakeDepth);
    }
    if (alpha < 0.004) discard;
    frag_color = vec4(flakeLook.rgb, alpha);
    // Draw buffers 1/2 are masked: no picking or exposure changes.
    frag_luma = vec4(0.0);
    frag_information = vec4(0.0);
}
};

class WinterSnowfall : GLSLMaterialBackend {
    immutable SnowfallStyle style;
    float cozy=1;
    Color4f tint=Color4f(.90f,.94f,1,1);
    float[16] lanterns=0;
    private GLuint vao;
    private GLint viewLoc,projectionLoc,cameraLoc,timeLoc,windOffsetLoc,cozyLoc,lanternsLoc,tintLoc;
    private GLint screenLoc,gustLoc,speedLoc,ambientLoc,sunLoc,sunDirectionLoc,sceneLoc;

    this(Owner owner,SnowfallStyle style=snowfallStyles[0]) {
        this.style=style;
        super(owner);
        cozy=cozyWinterLook().flakes;tint=cozyWinterLook().flakeTint;
        viewLoc=glGetUniformLocation(shaderProgram,"winterView");
        projectionLoc=glGetUniformLocation(shaderProgram,"winterProjection");
        cameraLoc=glGetUniformLocation(shaderProgram,"winterCamera");
        timeLoc=glGetUniformLocation(shaderProgram,"winterTime");
        windOffsetLoc=glGetUniformLocation(shaderProgram,"winterWindOffset");
        cozyLoc=glGetUniformLocation(shaderProgram,"winterCozyFlakes");
        lanternsLoc=glGetUniformLocation(shaderProgram,"winterLanterns[0]");
        tintLoc=glGetUniformLocation(shaderProgram,"winterFlakeTint");
        screenLoc=glGetUniformLocation(shaderProgram,"winterScreen");
        gustLoc=glGetUniformLocation(shaderProgram,"winterWindGust");
        speedLoc=glGetUniformLocation(shaderProgram,"winterWindSpeed");
        ambientLoc=glGetUniformLocation(shaderProgram,"winterAmbient");
        sunLoc=glGetUniformLocation(shaderProgram,"winterSun");
        sunDirectionLoc=glGetUniformLocation(shaderProgram,"winterSunDirection");
        sceneLoc=glGetUniformLocation(shaderProgram,"winterScenePosition");
        glGenVertexArrays(1,&vao);
    }
    ~this(){if(vao)glDeleteVertexArrays(1,&vao);}

    override string vertexShaderSrc(){return defines(style)~snowfallVertex~"\0";}
    override string fragmentShaderSrc(){return defines(style)~snowfallFragment~"\0";}
    override void bind(GenericMaterial material,RenderingContext* rc){}
    override void unbind(GenericMaterial material,RenderingContext* rc){}

    // scenePosition: the G-buffer eye-space positions, used for the soft landing.
    void draw(RenderingContext* rc,float seconds,GLuint scenePosition,int width,int height) {
        if(rc.shadowMode) return;
        GLint oldProgram,active,oldVAO,oldTexture;
        glGetIntegerv(GL_CURRENT_PROGRAM,&oldProgram);glGetIntegerv(GL_ACTIVE_TEXTURE,&active);
        glGetIntegerv(GL_VERTEX_ARRAY_BINDING,&oldVAO);
        glActiveTexture(GL_TEXTURE0);glGetIntegerv(GL_TEXTURE_BINDING_2D,&oldTexture);
        glUseProgram(shaderProgram);
        glUniformMatrix4fv(viewLoc,1,GL_FALSE,rc.viewMatrix.arrayof.ptr);
        glUniformMatrix4fv(projectionLoc,1,GL_FALSE,rc.projectionMatrix.arrayof.ptr);
        glUniform3fv(cameraLoc,1,rc.cameraPosition.arrayof.ptr);
        glUniform1f(timeLoc,seconds);glUniform1f(cozyLoc,cozy);
        glUniform4fv(lanternsLoc,4,lanterns.ptr);glUniform3fv(tintLoc,1,tint.arrayof.ptr);
        auto wind=snowWind(seconds);
        glUniform2f(windOffsetLoc,snowWindX*wind.travel,snowWindY*wind.travel);
        glUniform1f(gustLoc,wind.gust);glUniform1f(speedLoc,wind.speed);
        glUniform2f(screenLoc,cast(float)width,cast(float)height);
        Color4f ambient=Color4f(.3f,.3f,.3f,1),sun=Color4f(1,1,1,1);
        float energy=1,dx=0,dy=0,dz=1;
        if(auto env=rc.environment) {
            ambient=env.ambientConstant;sun=env.sunColor;energy=env.sunEnergy;
            auto direction=env.sunDirection;dx=direction.x;dy=direction.y;dz=direction.z;
        }
        glUniform3f(ambientLoc,ambient.r,ambient.g,ambient.b);
        glUniform3f(sunLoc,sun.r*energy,sun.g*energy,sun.b*energy);
        glUniform3f(sunDirectionLoc,dx,dy,dz);
        glUniform1i(sceneLoc,0);glBindTexture(GL_TEXTURE_2D,scenePosition);
        GLboolean oldDepthWrite,oldDepthTest,oldCull,oldBlend;
        GLboolean[4][2] oldMasks;
        GLint[4] oldBlendFactors;
        enum GLenum[4] blendParameters=[GL_BLEND_SRC_RGB,GL_BLEND_DST_RGB,GL_BLEND_SRC_ALPHA,GL_BLEND_DST_ALPHA];
        foreach(i,parameter;blendParameters) {
            if(glBlendFunci) glGetIntegeri_v(parameter,0,&oldBlendFactors[i]);
            else glGetIntegerv(parameter,&oldBlendFactors[i]);
        }
        foreach(i;0..2) glGetBooleani_v(GL_COLOR_WRITEMASK,i+1,oldMasks[i].ptr);
        glGetBooleanv(GL_DEPTH_WRITEMASK,&oldDepthWrite);
        oldDepthTest=glIsEnabled(GL_DEPTH_TEST);oldCull=glIsEnabled(GL_CULL_FACE);oldBlend=glIsEnabledi(GL_BLEND,0);
        glEnable(GL_DEPTH_TEST);glDepthMask(GL_FALSE);glDisable(GL_CULL_FACE);glEnablei(GL_BLEND,0);
        if(glBlendFunci) glBlendFunci(0,GL_SRC_ALPHA,GL_ONE_MINUS_SRC_ALPHA);
        else glBlendFunc(GL_SRC_ALPHA,GL_ONE_MINUS_SRC_ALPHA);
        // Draw buffers 1/2 are masked: precipitation cannot overwrite unit or
        // terrain picking, or drive the screen exposure.
        glColorMaski(1,GL_FALSE,GL_FALSE,GL_FALSE,GL_FALSE);
        glColorMaski(2,GL_FALSE,GL_FALSE,GL_FALSE,GL_FALSE);
        glBindVertexArray(vao);
        glDrawArrays(GL_TRIANGLES,0,style.total*6);
        glBindVertexArray(oldVAO);
        foreach(i,mask;oldMasks) glColorMaski(cast(GLuint)i+1,mask[0],mask[1],mask[2],mask[3]);
        glDepthMask(oldDepthWrite);
        if(!oldDepthTest) glDisable(GL_DEPTH_TEST);
        if(oldCull) glEnable(GL_CULL_FACE);
        if(!oldBlend) glDisablei(GL_BLEND,0);
        if(glBlendFuncSeparatei) glBlendFuncSeparatei(0,oldBlendFactors[0],oldBlendFactors[1],oldBlendFactors[2],oldBlendFactors[3]);
        else glBlendFuncSeparate(oldBlendFactors[0],oldBlendFactors[1],oldBlendFactors[2],oldBlendFactors[3]);
        glBindTexture(GL_TEXTURE_2D,oldTexture);glActiveTexture(active);
        glUseProgram(oldProgram);
    }
}
