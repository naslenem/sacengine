// copyright © tg
// distributed under the terms of the gplv3 license
// https://www.gnu.org/licenses/gpl-3.0.txt

module christmas_frost;

import core.time : MonoTime;
import dagon.core.ownership : Owner;
import dagon.graphics.environment : Environment;
import dagon.graphics.materials.generic : GenericMaterial;
import dagon.graphics.texture : Texture;
import derelict.opengl;
import dlib.core.memory : New;
import dlib.image : image;
import dlib.image.color : Color4f;
import levl : Tileset;
import nttData : bldgs,altarBaseTags,manalithTags,manafountTags,shrineTags;
import std.algorithm : clamp,max,min,canFind;

bool winterProtectedModel(char[4] tag) {
    // isBuilding also includes trees/rocks. Protect real temple assemblies
    // from their layout data, including every pillar and ultimate altar.
    static bool ready;
    static bool[char[4]] protectedModels;
    if(!ready) {
        foreach(layout;bldgs) if(layout.components.length && altarBaseTags.canFind(layout.components[0].tag))
            foreach(component;layout.components) protectedModels[component.tag]=true;
        foreach(tags;[manalithTags,manafountTags,shrineTags])
            foreach(model;tags) protectedModels[model]=true;
        ready=true;
    }
    return !!(tag in protectedModels);
}

// Winter versions are made while scenery materials load, never on a draw or
// terrain deformation. One source texture is shared by all its winter materials.
// The shader, geometry, alpha cutouts and shadow materials remain unchanged.
class FrostMaterials : Owner {
    private Texture[Texture] textures;
    private Texture[GenericMaterial] materials;
    private float strength;
    bool enabled=true;
    size_t generatedTextures,changedPixels,pixelBytes;
    double preparationMs=0;

    this(Owner owner,float strength=0.75f) {
        super(owner);
        this.strength=strength;
    }

    private static float smooth(float a,float b,float x) {
        float t=clamp((x-a)/(b-a),0.0f,1.0f);
        return t*t*(3-2*t);
    }

    private static float leafWeight(float r,float g,float b) {
        return smooth(0.008f,0.105f,g-max(0.96f*r,0.94f*b));
    }

    private Texture prepareTexture(Texture original) {
        if(auto result=original in textures) return *result;
        textures[original]=original;
        auto source=original.image;
        // Native scenery uses RGB8/RGBA8. Other/replacement formats are retained.
        if(!source || (source.channels!=3 && source.channels!=4) ||
            source.data.length!=source.width*source.height*source.channels) return original;
        auto channels=source.channels;
        auto data=source.data;
        size_t visible=0,leaves=0;
        foreach(i;0..source.width*source.height) {
            auto p=i*channels;
            if(channels==4 && data[p+3]==0) continue;
            ++visible;
            if(leafWeight(data[p]/255.0f,data[p+1]/255.0f,data[p+2]/255.0f)>.25f) ++leaves;
        }
        if(!visible || leaves<max(cast(size_t)8,visible/50)) return original;
        auto frozen=image(source.width,source.height,channels);
        frozen.data[]=data[]; // Alpha is copied byte for byte, including cutouts.
        foreach(i;0..source.width*source.height) {
            auto p=i*channels;
            if(channels==4 && data[p+3]==0) continue;
            float r=data[p]/255.0f,g=data[p+1]/255.0f,b=data[p+2]/255.0f;
            float leaf=leafWeight(r,g,b);
            if(leaf<.001f) continue;
            float luma=.2126f*r+.7152f*g+.0722f*b;
            float highlight=smooth(.07f,.53f,luma);
            float muted=clamp(strength*.72f*leaf,0.0f,1.0f);
            float rime=clamp(strength*leaf*(.18f+.44f*highlight),0.0f,.88f);
            float frost=.35f+.65f*highlight;
            // Painted leaf veins supply the frost detail; no extra repeating noise.
            r=(r*(1-muted)+luma*.85f*muted)*(1-rime)+.64f*frost*rime;
            g=(g*(1-muted)+luma*.96f*muted)*(1-rime)+.73f*frost*rime;
            b=(b*(1-muted)+luma*1.03f*muted)*(1-rime)+.79f*frost*rime;
            frozen.data[p]=cast(ubyte)clamp(r*255+.5f,0.0f,255.0f);
            frozen.data[p+1]=cast(ubyte)clamp(g*255+.5f,0.0f,255.0f);
            frozen.data[p+2]=cast(ubyte)clamp(b*255+.5f,0.0f,255.0f);
            ++changedPixels;
        }
        // Texture creation changes GL state. Save/restore it once at load time.
        GLint active,previous,wrapS,wrapT;
        glGetIntegerv(GL_ACTIVE_TEXTURE,&active);
        glActiveTexture(GL_TEXTURE0);
        glGetIntegerv(GL_TEXTURE_BINDING_2D,&previous);
        glBindTexture(GL_TEXTURE_2D,original.tex);
        glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,&wrapS);
        glGetTexParameteriv(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,&wrapT);
        auto result=New!Texture(frozen,this);
        glBindTexture(GL_TEXTURE_2D,result.tex);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_S,wrapS);
        glTexParameteri(GL_TEXTURE_2D,GL_TEXTURE_WRAP_T,wrapT);
        result.useMipmapFiltering=original.useMipmapFiltering;
        result.useLinearFiltering=original.useLinearFiltering;
        result.translation=original.translation; result.scale=original.scale;
        result.rotation=original.rotation;
        glBindTexture(GL_TEXTURE_2D,previous); glActiveTexture(active);
        textures[original]=result;
        ++generatedTextures; pixelBytes+=frozen.data.length;
        return result;
    }

    void prepare(GenericMaterial original) {
        if(!original || original in materials) return;
        auto start=MonoTime.currTime;
        scope(exit) preparationMs+=(MonoTime.currTime-start).total!"hnsecs"/10000.0;
        materials[original]=null;
        auto diffuse="diffuse" in original.inputs;
        auto emission="emission" in original.inputs;
        if(!diffuse || !diffuse.texture || (emission && emission.texture)) return;
        auto frozen=prepareTexture(diffuse.texture);
        if(frozen is diffuse.texture) return;
        materials[original]=frozen;
    }

    Texture select(GenericMaterial original) {
        if(enabled) if(auto result=original in materials) return *result;
        return null;
    }
}

// Palette changes use the existing lighting/fog uniforms. Fog distances, sun,
// exposure and point lights are retained. Luminance is preserved per color.
void applyWinterAtmosphere(Environment env,Tileset realm,float strength=1.0f) {
    Color4f cool;
    final switch(realm) with(Tileset) {
        case persephone: cool=Color4f(.78f,.94f,1.10f,1); break;
        case pyro: cool=Color4f(.96f,.91f,1.03f,1); break;
        case james: cool=Color4f(.88f,.96f,1.06f,1); break;
        case stratos: cool=Color4f(.86f,.97f,1.06f,1); break;
        case charnel: cool=Color4f(.87f,.90f,1.06f,1); break;
        case ethereal: cool=Color4f(.86f,.96f,1.06f,1); break;
    }
    static Color4f tint(Color4f original,Color4f target,float amount) {
        float luminance=.2126f*original.r+.7152f*original.g+.0722f*original.b;
        float targetLuma=.2126f*target.r+.7152f*target.g+.0722f*target.b;
        float scale=luminance/max(.0001f,targetLuma);
        return Color4f(original.r*(1-amount)+target.r*scale*amount,
            original.g*(1-amount)+target.g*scale*amount,
            original.b*(1-amount)+target.b*scale*amount,original.a);
    }
    env.ambientConstant=tint(env.ambientConstant,cool,.30f*strength);
    env.fogColor=tint(env.fogColor,cool,.40f*strength);
}
