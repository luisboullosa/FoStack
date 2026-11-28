#!/usr/bin/env python3
"""
Extract focus distance from Nikon NEF files using piexif (handles MakerNote).
"""
import os
import sys
from pathlib import Path

try:
    import piexif
except ImportError:
    print("Installing piexif...")
    os.system(f"{sys.executable} -m pip install piexif -q")
    import piexif

def inspect_nef_exif(nef_path):
    """
    Extract EXIF from NEF file, including Nikon MakerNote where focus distance is stored.
    """
    try:
        exif_dict = piexif.load(str(nef_path))
        
        # Standard EXIF
        result = {
            "standard": {},
            "makernote": {},
            "has_focus_data": False
        }
        
        # Read standard EXIF
        for ifd in ("0th", "Exif", "GPS"):
            if ifd in exif_dict:
                for tag in exif_dict[ifd]:
                    tag_name = piexif.TAGS[ifd][tag]["name"]
                    value = exif_dict[ifd][tag]
                    
                    if isinstance(value, bytes):
                        try:
                            value = value.decode('utf-8', errors='ignore')
                        except:
                            value = str(value)
                    
                    result["standard"][tag_name] = value
                    
                    # Check for focus-related tags
                    if "focus" in tag_name.lower() or "distance" in tag_name.lower():
                        result["has_focus_data"] = True
        
        # Try to read MakerNote (Nikon-specific)
        if "Exif" in exif_dict:
            exif_ifd = exif_dict["Exif"]
            if piexif.ExifIFD.MakerNote in exif_ifd:
                # MakerNote is in Exif IFD
                # Nikon stores focus distance in MakerNote
                try:
                    makernote = exif_ifd[piexif.ExifIFD.MakerNote]
                    result["makernote"]["raw"] = str(makernote)[:200]  # First 200 chars
                except Exception as e:
                    result["makernote"]["error"] = str(e)
        
        return result
    
    except Exception as e:
        return {"error": str(e)}

def main():
    test4_path = Path(__file__).resolve().parent.parent / "tests" / "images" / "test4"
    
    print("\n=== NEF Focus Distance Check (piexif) ===")
    print("Extracting EXIF/MakerNote from Nikon RAW files\n")
    
    nef_files = sorted(list(test4_path.glob("*.NEF")))[:5]
    
    if not nef_files:
        print("No NEF files found in test4")
        return
    
    print(f"Found {len(nef_files)} NEF files\n")
    
    has_focus = False
    
    for nef_file in nef_files:
        print(f"File: {nef_file.name}")
        result = inspect_nef_exif(nef_file)
        
        if "error" in result:
            print(f"  ✗ Error: {result['error']}")
            continue
        
        if result["standard"]:
            print("  Standard EXIF:")
            for key, val in list(result["standard"].items())[:5]:  # Show first 5
                if isinstance(val, bytes):
                    val = val[:50]
                print(f"    {key}: {val}")
            
            if "FocalLength" in result["standard"]:
                print(f"    ... (and {len(result['standard']) - 5} more tags)")
        
        if result["has_focus_data"]:
            has_focus = True
            print("  ✓ Focus-related EXIF found")
        
        if result["makernote"]:
            print(f"  MakerNote present: {result['makernote'].get('raw', 'N/A')[:50]}")
        
        print()
    
    print("=== Summary ===")
    if has_focus:
        print("✓ Focus distance or focus-related EXIF found in NEF files")
        print("  Can be used for alignment optimization.")
    else:
        print("✗ No standard focus distance EXIF found")
        print("\nNote: Nikon cameras store focus data in proprietary MakerNote (requires")
        print("specialized tools like exiftool). Standard EXIF SubjectDistance is not")
        print("recorded by most Nikon DSLRs. Your handheld captures likely don't have")
        print("this metadata even in the original NEF files.")

if __name__ == "__main__":
    main()
