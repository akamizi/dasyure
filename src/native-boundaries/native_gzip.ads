with Ada.Streams;
with Ada.Strings.Unbounded;
package Native_GZip is
   function Compress_Max (Data : Ada.Streams.Stream_Element_Array)
     return Ada.Strings.Unbounded.Unbounded_String;
end Native_GZip;
