# The ML Kit text recognition plugin references the Devanagari recognizer,
# which Spellbook doesn't include.
-dontwarn com.google.mlkit.vision.text.devanagari.DevanagariTextRecognizerOptions$Builder
-dontwarn com.google.mlkit.vision.text.devanagari.DevanagariTextRecognizerOptions

# ML Kit and its Flutter plugins load parts of themselves by reflection;
# keep them whole.
-keep class com.google.mlkit.** { *; }
-keep class com.google.android.gms.internal.mlkit_** { *; }
-keep class com.google.android.gms.common.** { *; }
-keep class com.google_mlkit_** { *; }
-keep class com.google_mlkit_commons.** { *; }
-keep class com.pichillilorenzo.** { *; }
