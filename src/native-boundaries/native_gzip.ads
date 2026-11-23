with Ada.Streams;
with Ada.Strings.Unbounded;
package Native_GZip is
   function Compress_Max (Data : Ada.Streams.Stream_Element_Array)
     return Ada.Strings.Unbounded.Unbounded_String;
   --  The same from a body that is never copied whole onto the secondary
   --  stack: it goes in slices into a buffer freed once compressed.
   function Compress_Max (Data : Ada.Strings.Unbounded.Unbounded_String)
     return Ada.Strings.Unbounded.Unbounded_String;
end Native_GZip;
