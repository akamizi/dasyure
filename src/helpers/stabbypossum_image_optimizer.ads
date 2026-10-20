with Stabbypossum_Image_Optimization_Helpers;

package Stabbypossum_Image_Optimizer is
   type Optimization_Status is
     (Not_An_Image,
      Optimized,
      Preserved_Animated_GIF,
      Invalid_Image,
      Processing_Failed,
      Size_Target_Failed);

   type Optimization_Result is record
      Status          : Optimization_Status := Processing_Failed;
      Kind            : Stabbypossum_Image_Optimization_Helpers.Image_Kind :=
        Stabbypossum_Image_Optimization_Helpers.Unsupported_Image;
      Original_Bytes  : Natural := 0;
      Final_Bytes     : Natural := 0;
      Original_Width  : Natural := 0;
      Original_Height : Natural := 0;
      Final_Width     : Natural := 0;
      Final_Height    : Natural := 0;
      Frame_Count     : Natural := 0;
      Resize_Passes   : Natural := 0;
   end record;

   function Accepted (Result : Optimization_Result) return Boolean;

   --  Mutates only Path and never changes its name.  Path is an upload
   --  staging file which has not yet been exposed through a media URL.
   function Optimize_In_Place
     (Path              : String;
      Original_Filename : String) return Optimization_Result;
end Stabbypossum_Image_Optimizer;
