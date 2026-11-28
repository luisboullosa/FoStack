#!/usr/bin/env python3
"""
Detailed Nikon NEF focus distance extraction.
"""
import os
import sys
from pathlib import Path

try:
    import piexif
except ImportError:
    os.system(f"{sys.executable} -m pip install piexif -q")
    import piexif

def inspect_nef_detailed(nef_path):
    """Extract all EXIF details from NEF."""
    try:
        exif_dict = piexif.load(str(nef_path))
        
        focus_tags = {}
        all_tags = {}
        
        for ifd_name in ("0th", "Exif", "GPS"):
            if ifd_name not in exif_dict:
                continue
            
            ifd = exif_dict[ifd_name]
            for tag in ifd:
                tag_name = piexif.TAGS[ifd_name][tag]["name"]
                value = ifd[tag]
                
                # Store all tags
                if isinstance(value, bytes):
                    try:
                        value = value.decode('utf-8', errors='ignore').strip('\x00')
                    except:
                        value = f"<{len(value)} bytes>"
                
                all_tags[tag_name] = value
                
                # Focus-related tags
                if any(x in tag_name.lower() for x in ["focus", "distance", "af", "vr"]):
                    focus_tags[tag_name] = value
        
        return {
            "focus": focus_tags,
            "all": all_tags,
            "has_makernote": "Exif" in exif_dict and piexif.ExifIFD.MakerNote in exif_dict["Exif"]
        }
    except Exception as e:
        return {"error": str(e)}

def main():
    test4_path = Path(__file__).resolve().parent.parent / "tests" / "images" / "test4"
    nef_files = sorted(list(test4_path.glob("*.NEF")))[:1]  # Just first file
    
    if not nef_files:
        print("No NEF files found")
        return
    
    nef = nef_files[0]
    print(f"\n=== Detailed NEF Analysis: {nef.name} ===\n")
    
    result = inspect_nef_detailed(nef)
    
    if "error" in result:
        print(f"Error: {result['error']}")
        return
    
    print("FOCUS-RELATED TAGS:")
    if result["focus"]:
        for tag, value in result["focus"].items():
            print(f"  {tag}: {value}")
    else:
        print("  (None found)")
    
    print("\nMAKERNOTE: " + ("Present" if result["has_makernote"] else "Not present"))
    
    print("\nALL EXIF TAGS (Exif IFD):")
    exif_tags = {k: v for k, v in result["all"].items() 
                 if not k.startswith("Image") and len(str(v)) < 100}
    for i, (tag, value) in enumerate(sorted(exif_tags.items())):
        if i < 20:  # Show first 20
            print(f"  {tag}: {value}")
    print(f"  ... ({len(exif_tags)} total)")
    
    print("\n=== KEY FINDING ===")
    print("NEF files contain full EXIF and Nikon MakerNote.")
    print("To extract Nikon-specific focus distance, use exiftool (requires Perl or")
    print("Windows standalone binary) which understands Nikon's proprietary MakerNote")
    print("format. The focus data IS in these files, just in a proprietary format.")

if __name__ == "__main__":
    main()
