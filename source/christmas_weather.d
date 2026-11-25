// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_weather;

// Everything here belongs to the renderer. No game objects, map data, collision
// geometry or simulation random numbers are changed by the winter theme.
import dagon.core.ownership : Owner;
import dlib.core.memory : New;
import dagon.graphics.gbuffer : GeometryPassBackend;
import dagon.graphics.materials.generic : GenericMaterial, GLSLMaterialBackend;
import dagon.graphics.materials.terrain2 : TerrainBackend2;
import dagon.graphics.rc : RenderingContext;
import derelict.opengl;
import std.exception : enforce;
import std.string : indexOf, replace;
import christmas_ground : WinterGroundProfiles,winterGroundMaterial;
import sacmap : SacMap;
import christmas_frost : FrostMaterials;
import christmas_wind : WindTerrainField,snowWind,snowWindX,snowWindY,snowWindShader;
import christmas_cozy : cozyWinterLook;
import dlib.image.color : Color4f;
import std.algorithm : max;

private string insertBeforeMain(string shader, string declarations) {
    enum marker = "void main()";
    enforce(shader.indexOf(marker) >= 0, "Winter shader: main function missing");
    return shader.replace(marker, declarations ~ "\n" ~ marker);
}

private string replaceChecked(string shader, string marker, string replacement) {
    enforce(shader.indexOf(marker) >= 0, "Winter shader: material interface changed");
    return shader.replace(marker, replacement) ~ "\0";
}

private enum snowSurface = q{
    uniform mat4 winterInvView;
    uniform float winterCoverage;

    float winterHash(vec2 p) {
        vec3 h = fract(vec3(p.xyx) * 0.1031);
        h += dot(h, h.yzx + 33.33);
        return fract((h.x + h.y) * h.z);
    }

    float winterNoise(vec2 p) {
        vec2 cell = floor(p), f = fract(p);
        f = f*f*(3.0 - 2.0*f);
        return mix(mix(winterHash(cell), winterHash(cell + vec2(1,0)), f.x),
                   mix(winterHash(cell + vec2(0,1)), winterHash(cell + vec2(1,1)), f.x), f.y);
    }

    float winterMask(vec3 position, vec3 normal) {
        // Wide, uneven patches. Snow settles on tops, leaving walls and cliffs
        // readable. World coordinates keep the pattern still when the view moves.
        float patch = 0.72*winterNoise(position.xy*0.115)
                    + 0.28*winterNoise(position.xy*0.49 + 19.0);
        float upward = smoothstep(0.32, 0.88, normal.z);
        return upward*smoothstep(1.0-winterCoverage-0.13,
                                 1.0-winterCoverage+0.13, patch);
    }

    vec3 winterTint(vec3 position) {
        float grain = winterNoise(position.xy*11.0 + position.z);
        return vec3(0.77, 0.84, 0.90)*(0.93 + 0.07*grain);
    }
};

private enum groundSnowSurface = q{
    float winterGroundMask(vec3 normal) {
        // Continuous snow on flat ground and slopes. Only steep rock faces
        // transition to the original material; noise never opens grass patches.
        return smoothstep(0.12, 0.60, normal.z)*clamp(winterCoverage, 0.0, 1.0);
    }

    vec3 winterGroundTint(vec3 position) {
        float wind = winterNoise(position.xy*0.13 + vec2(11.0, 37.0));
        float ripples = sin(dot(position.xy, vec2(0.43, 0.19)) + 4.0*wind);
        return winterTint(position)*(0.95 + 0.05*wind + 0.012*ripples);
    }
};

// Extend the existing shaders rather than changing Dagon or the terrain mesh.
// Displacement spells, shadows, selection IDs and the original alpha cutouts
// continue to use their usual rendering paths.
class WinterTerrainBackend : TerrainBackend2 {
    private GLint inverseViewLoc, coverageLoc, driftLoc;
    private GLint profilesLoc,originalLoc,tileLoc,realmLoc,scarredLoc,richnessLoc,windLoc,tintLoc;
    protected WinterGroundProfiles profiles;
    WindTerrainField weatherField;
    float weatherAmount=1.0f;
    float cozy=1.0f;
    private GLint cozyLoc;
    float glow=1;
    private GLint glowLoc,glowCountLoc,glowLanternsLoc;
    private float[16] glowLanterns=0;
    private int glowCount=0;
    private GLint weatherFieldLoc,weatherAmountLoc;
    private bool weatherBound;
    float coverage = 1.0f;
    float richness=1.0f,windStrength=0.75f,tintStrength=0.12f;

    this(Owner owner) {
        super(owner);
        cozy=cozyWinterLook().ground;
        weatherField=New!WindTerrainField(this);
        cozyLoc=glGetUniformLocation(shaderProgram,"winterCozy");
        glowLoc=glGetUniformLocation(shaderProgram,"winterCozyGlow");
        glowCountLoc=glGetUniformLocation(shaderProgram,"winterGlowCount");
        glowLanternsLoc=glGetUniformLocation(shaderProgram,"winterGlowLanterns[0]");
        weatherFieldLoc=glGetUniformLocation(shaderProgram,"winterTerrainField");
        weatherAmountLoc=glGetUniformLocation(shaderProgram,"winterTerrainWind");
        inverseViewLoc = glGetUniformLocation(shaderProgram, "winterInvView");
        coverageLoc = glGetUniformLocation(shaderProgram, "winterCoverage");
        driftLoc = glGetUniformLocation(shaderProgram, "winterDrift");
        profilesLoc=glGetUniformLocation(shaderProgram,"winterProfiles");
        originalLoc=glGetUniformLocation(shaderProgram,"winterOriginalTile");
        tileLoc=glGetUniformLocation(shaderProgram,"winterTile");
        realmLoc=glGetUniformLocation(shaderProgram,"winterRealm");
        scarredLoc=glGetUniformLocation(shaderProgram,"winterScarred");
        richnessLoc=glGetUniformLocation(shaderProgram,"winterRichness");
        windLoc=glGetUniformLocation(shaderProgram,"winterWindStrength");
        tintLoc=glGetUniformLocation(shaderProgram,"winterTintStrength");
    }

    override string fragmentShaderSrc() {
        auto shader = insertBeforeMain(super.fragmentShaderSrc(), snowSurface ~ groundSnowSurface ~ snowWindShader ~ winterGroundMaterial ~ "\nuniform int winterDrift;\n");
        return replaceChecked(shader, "float geomMask = float(layer > 0);", q{
            if (winterDrift != 0) {
                float rim = length(2.0*texCoord-1.0);
                float feather = 1.0-smoothstep(0.82,1.0,rim);
                if (winterHash(floor(gl_FragCoord.xy)) > feather) discard;
            }
            vec3 winterPosition = (winterInvView*vec4(eyePosition,1)).xyz;
            vec3 winterNormal = normalize((winterInvView*vec4(eyeNormal,0)).xyz);
            float snow = winterGroundMask(winterNormal);
            WinterGroundSample coating=winterGroundSample(winterPosition,winterNormal,N,texCoord,colorColor.rgb,diffuseColor.rgb);
            totalColor.rgb = mix(totalColor.rgb,
                coating.color, snow);
            N = normalize(mix(N,coating.normal,snow));
            rms.rg = mix(rms.rg, vec2(coating.roughness,0.0), snow);
            emission *= 1.0-snow;
            emission += snow*coating.glow;
            float geomMask = float(layer > 0);
        });
    }

    override void bind(GenericMaterial material, RenderingContext* rc) {
        super.bind(material, rc);
        weatherBound=false;
        glUniform1f(cozyLoc,cozy);
        glUniform1f(glowLoc,glow);glUniform1i(glowCountLoc,glowCount);
        glUniform4fv(glowLanternsLoc,4,glowLanterns.ptr);
        glUniform1i(weatherFieldLoc,9);glUniform1f(weatherAmountLoc,weatherAmount);
        glUniformMatrix4fv(inverseViewLoc, 1, GL_FALSE, rc.invViewMatrix.arrayof.ptr);
        glUniform1f(coverageLoc, coverage);
        int drift=0;
        if(material) if(auto input="winterDrift" in material.inputs) drift=input.asInteger;
        glUniform1i(driftLoc,drift);
        glUniform1i(profilesLoc,7); glUniform1i(originalLoc,8);
        glUniform1i(tileLoc,-1); glUniform1i(scarredLoc,0);
        glUniform1f(richnessLoc,richness); glUniform1f(windLoc,windStrength); glUniform1f(tintLoc,tintStrength);
    }

    void selectGround(B)(SacMap!B map,int tile,bool scarred=false) {
        if(!profiles) profiles=New!WinterGroundProfiles(this);
        profiles.prepare(map);
        glUniform1i(realmLoc,cast(int)map.tileset);
        glUniform1i(tileLoc,tile>=0 && tile<256?tile:-1);
        glUniform1i(scarredLoc,scarred?1:0);
        GLint oldActive; glGetIntegerv(GL_ACTIVE_TEXTURE,&oldActive);
        glActiveTexture(GL_TEXTURE7); glBindTexture(GL_TEXTURE_2D,profiles.texture);
        glActiveTexture(GL_TEXTURE8); map.textures[tile>=0 && tile<256?tile:0].bind();
        if(weatherAmount>0 && tile>=0) {
            weatherField.prepare(map);
            if(!weatherBound) {glActiveTexture(GL_TEXTURE9);glBindTexture(GL_TEXTURE_2D,weatherField.texture);weatherBound=true;}
        }
        glActiveTexture(oldActive);
    }

    void clearLanterns(){glowLanterns[]=0;glowCount=0;}
    void setLanterns(float[16] lamps){
        glowLanterns=lamps;glowCount=0;
        foreach(i;0..4)if(lamps[4*i+3]>0){
            float reach=max(8.0f,lamps[4*i+3]*1.9f);
            glowLanterns[4*i+3]=1/(reach*reach);++glowCount;
        }
    }
}

// This backend is only substituted while drawing opaque scenery/buildings.
// Creatures, particles, summoned outlines and UI never receive this coating.
class WinterObjectBackend : GeometryPassBackend {
    private GLint inverseViewLoc, coverageLoc;
    float coverage = 0.70f;
    FrostMaterials frost;

    this(Owner owner) {
        super(owner);
        frost=New!FrostMaterials(this,cozyWinterLook().leafFrost);
        inverseViewLoc = glGetUniformLocation(shaderProgram, "winterInvView");
        coverageLoc = glGetUniformLocation(shaderProgram, "winterCoverage");
    }

    override string fragmentShaderSrc() {
        auto shader = insertBeforeMain(super.fragmentShaderSrc(), snowSurface);
        return replaceChecked(shader, "float geomMask = float(layer > 0);", q{
            vec3 winterPosition = (winterInvView*vec4(eyePosition,1)).xyz;
            vec3 winterNormal = normalize((winterInvView*vec4(eyeNormal,0)).xyz);
            float snow = winterMask(winterPosition, winterNormal);
            diffuseColor.rgb = mix(diffuseColor.rgb, winterTint(winterPosition), snow);
            N = normalize(mix(N, normalize(eyeNormal), 0.88*snow));
            rms.rg = mix(rms.rg, vec2(0.96,0.0), snow);
            emission *= 1.0-snow;
            float geomMask = float(layer > 0);
        });
    }

    override void bind(GenericMaterial material, RenderingContext* rc) {
        // Keep native normal/PBR/default texture preparation on the real
        // material. Only its diffuse binding is borrowed for this GL call;
        // the shared material and all shadow references are restored at once.
        auto frozen=frost.select(material);
        auto diffuse="diffuse" in material.inputs;
        auto original=diffuse?diffuse.texture:null;
        if(frozen) diffuse.texture=frozen;
        scope(exit) if(frozen) ("diffuse" in material.inputs).texture=original;
        super.bind(material, rc);
        glUniformMatrix4fv(inverseViewLoc, 1, GL_FALSE, rc.invViewMatrix.arrayof.ptr);
        glUniform1f(coverageLoc, coverage);
    }
}

class ChristmasSnowfall : GLSLMaterialBackend {
    enum numFlakes = 6144;
    private GLuint vao;
    private GLint viewLoc, projectionLoc, cameraLoc, timeLoc,windOffsetLoc;
    private GLint cozyLoc,lanternsLoc,tintLoc;
    float cozy=1;
    Color4f tint=Color4f(.90f,.94f,1,1);
    float[16] lanterns=0;

    this(Owner owner) {
        super(owner);
        cozy=cozyWinterLook().flakes;tint=cozyWinterLook().flakeTint;
        viewLoc = glGetUniformLocation(shaderProgram, "winterView");
        projectionLoc = glGetUniformLocation(shaderProgram, "winterProjection");
        cameraLoc = glGetUniformLocation(shaderProgram, "winterCamera");
        timeLoc = glGetUniformLocation(shaderProgram, "winterTime");
        windOffsetLoc=glGetUniformLocation(shaderProgram,"winterWindOffset");
        cozyLoc=glGetUniformLocation(shaderProgram,"winterCozyFlakes");
        lanternsLoc=glGetUniformLocation(shaderProgram,"winterLanterns[0]");
        tintLoc=glGetUniformLocation(shaderProgram,"winterFlakeTint");
        glGenVertexArrays(1, &vao);
    }

    ~this() {
        if (vao) glDeleteVertexArrays(1, &vao);
    }

    override string vertexShaderSrc() { return q{
        #version 330 core
        uniform mat4 winterView, winterProjection;
        uniform vec3 winterCamera;
        uniform float winterTime;
        uniform vec2 winterWindOffset;
        uniform float winterCozyFlakes;
        uniform vec4 winterLanterns[4];
        uniform vec3 winterFlakeTint;
        out vec2 flakeUV;
        out float flakeAlpha;
        out vec3 flakeColor;

        float hash(float n) { return fract(sin(n*127.1 + 311.7)*43758.5453); }

        void main() {
            int i = gl_VertexID/6, corner = gl_VertexID%6;
            const vec2 corners[6] = vec2[6](vec2(-1,-1),vec2(1,-1),vec2(1,1),
                                           vec2(-1,-1),vec2(1,1),vec2(-1,1));
            float seed = float(i) + 1.0;
            vec3 span = vec3(110,110,64);
            vec3 anchor = vec3(hash(seed),hash(seed+811.0),hash(seed+231.0))*span;
            float speed = mix(1.0,2.15,hash(seed+49.0));
            speed*=1.0-.22*winterCozyFlakes;
            vec3 drift = vec3(winterWindOffset.x + 0.6*sin(winterTime*0.65 + seed),
                             winterWindOffset.y + 0.35*cos(winterTime*0.43 + seed),
                             -speed*winterTime);
            vec3 p = mod(anchor + drift - winterCamera + span*0.5, span)
                   + winterCamera - span*0.5;
            float distanceToCamera = length(p-winterCamera);
            flakeAlpha = mix(0.48,0.84,hash(seed+93.0))
                       * smoothstep(1.8,4.0,distanceToCamera)
                       * (1.0-smoothstep(42.0,54.0,length(p.xy-winterCamera.xy)));
            vec4 eye = winterView*vec4(p,1);
            float radius = mix(0.034,0.098,hash(seed+17.0));
            float fluffy=step(.88,hash(seed+173.0))*(1.0-smoothstep(12.0,28.0,distanceToCamera))*winterCozyFlakes;
            radius*=1.0+.85*fluffy;
            flakeAlpha*=1.0-.20*fluffy;
            float warmth=0.0;
            for(int light=0;light<4;++light) {
                vec4 lamp=winterLanterns[light];
                vec3 delta=p-lamp.xyz;
                float influence=max(0.0,1.0-dot(delta,delta)/max(.001,lamp.w*lamp.w));
                warmth=max(warmth,influence*influence*step(.1,lamp.w));
            }
            flakeColor=mix(winterFlakeTint,vec3(1.0,.80,.53),.65*warmth*winterCozyFlakes);
            flakeUV = corners[corner];
            eye.xy += flakeUV*radius;
            gl_Position = winterProjection*eye;
        }
    }; }

    override string fragmentShaderSrc() { return q{
        #version 330 core
        in vec2 flakeUV;
        in float flakeAlpha;
        in vec3 flakeColor;
        layout(location=0) out vec4 frag_color;
        layout(location=1) out vec4 frag_luma;
        layout(location=2) out vec4 frag_information;
        void main() {
            float r = length(flakeUV);
            float alpha = (1.0-smoothstep(0.04,1.0,r))*flakeAlpha;
            if (alpha < 0.015) discard;
            frag_color = vec4(flakeColor,alpha);
            frag_luma = vec4(0,0,0,alpha);
            // Draw buffers 1/2 are masked below: precipitation cannot overwrite
            // unit/terrain picking or drive the screen exposure.
            frag_information = vec4(0);
        }
    }; }

    override void bind(GenericMaterial material, RenderingContext* rc) {
        glUseProgram(shaderProgram);
        glUniformMatrix4fv(viewLoc, 1, GL_FALSE, rc.viewMatrix.arrayof.ptr);
        glUniformMatrix4fv(projectionLoc, 1, GL_FALSE, rc.projectionMatrix.arrayof.ptr);
        glUniform3fv(cameraLoc, 1, rc.cameraPosition.arrayof.ptr);
    }

    override void unbind(GenericMaterial material, RenderingContext* rc) {}

    void draw(RenderingContext* rc, float seconds) {
        if (rc.shadowMode) return;
        GLint oldProgram;
        glGetIntegerv(GL_CURRENT_PROGRAM, &oldProgram);
        bind(null, rc);
        glUniform1f(timeLoc, seconds);
        glUniform1f(cozyLoc,cozy);
        glUniform4fv(lanternsLoc,4,lanterns.ptr);
        glUniform3fv(tintLoc,1,tint.arrayof.ptr);
        auto wind=snowWind(seconds);
        glUniform2f(windOffsetLoc,snowWindX*wind.travel,snowWindY*wind.travel);
        // One batch, no per-flake allocation and no CPU particle simulation.
        GLint oldVAO;
        glGetIntegerv(GL_VERTEX_ARRAY_BINDING, &oldVAO);
        GLboolean oldDepthWrite, oldCull, oldBlend;
        GLboolean[4][2] oldMasks;
        GLint[4] oldBlendFactors;
        enum GLenum[4] blendParameters = [GL_BLEND_SRC_RGB, GL_BLEND_DST_RGB,
            GL_BLEND_SRC_ALPHA, GL_BLEND_DST_ALPHA];
        foreach (i, parameter; blendParameters) {
            if (glBlendFunci) glGetIntegeri_v(parameter, 0, &oldBlendFactors[i]);
            else glGetIntegerv(parameter, &oldBlendFactors[i]);
        }
        foreach (i; 0..2) glGetBooleani_v(GL_COLOR_WRITEMASK, i+1, oldMasks[i].ptr);
        glGetBooleanv(GL_DEPTH_WRITEMASK, &oldDepthWrite);
        oldCull = glIsEnabled(GL_CULL_FACE);
        oldBlend = glIsEnabledi(GL_BLEND, 0);
        glDepthMask(GL_FALSE);
        glDisable(GL_CULL_FACE);
        glEnablei(GL_BLEND, 0);
        if (glBlendFunci) glBlendFunci(0, GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
        else glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
        glColorMaski(1, GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);
        glColorMaski(2, GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);
        glBindVertexArray(vao);
        glDrawArrays(GL_TRIANGLES, 0, numFlakes*6);
        glBindVertexArray(oldVAO);
        foreach (i, mask; oldMasks) glColorMaski(cast(GLuint)i+1, mask[0], mask[1], mask[2], mask[3]);
        glDepthMask(oldDepthWrite);
        if (oldCull) glEnable(GL_CULL_FACE);
        if (!oldBlend) glDisablei(GL_BLEND, 0);
        if (glBlendFuncSeparatei) glBlendFuncSeparatei(0, oldBlendFactors[0], oldBlendFactors[1],
            oldBlendFactors[2], oldBlendFactors[3]);
        else glBlendFuncSeparate(oldBlendFactors[0], oldBlendFactors[1],
            oldBlendFactors[2], oldBlendFactors[3]);
        glUseProgram(oldProgram);
    }
}
