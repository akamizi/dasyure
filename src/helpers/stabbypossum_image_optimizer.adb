with Ada.Directories;
with Ada.Exceptions;
with Ada.Strings.Fixed;
with Interfaces.C;
with Interfaces.C.Strings;
with System;

with Stabbypossum_FS;
with Stabbypossum_Log;

package body Stabbypossum_Image_Optimizer is
   package C renames Interfaces.C;
   package C_Strings renames Interfaces.C.Strings;
   package Policy renames Stabbypossum_Image_Optimization_Helpers;

   use type C.size_t;
   use type C.unsigned;
   use type C_Strings.chars_ptr;
   use type System.Address;
   use type Ada.Directories.File_Size;
   use type Policy.Image_Kind;
   use type Policy.Optimization_Decision;

   procedure Magick_Wand_Genesis
   with Import, Convention => C, External_Name => "MagickWandGenesis";

   function New_Magick_Wand return System.Address
   with Import, Convention => C, External_Name => "NewMagickWand";

   function Destroy_Magick_Wand
     (Wand : System.Address) return System.Address
   with Import, Convention => C, External_Name => "DestroyMagickWand";

   function Magick_Ping_Image
     (Wand : System.Address;
      Path : C_Strings.chars_ptr) return C.unsigned
   with Import, Convention => C, External_Name => "MagickPingImage";

   function Magick_Get_Image_Format
     (Wand : System.Address) return C_Strings.chars_ptr
   with Import, Convention => C, External_Name => "MagickGetImageFormat";

   function Magick_Get_Number_Images
     (Wand : System.Address) return C.size_t
   with Import, Convention => C, External_Name => "MagickGetNumberImages";

   function Magick_Get_Image_Width
     (Wand : System.Address) return C.size_t
   with Import, Convention => C, External_Name => "MagickGetImageWidth";

   function Magick_Get_Image_Height
     (Wand : System.Address) return C.size_t
   with Import, Convention => C, External_Name => "MagickGetImageHeight";

   function Magick_Relinquish_Memory
     (Value : C_Strings.chars_ptr) return C_Strings.chars_ptr
   with Import, Convention => C, External_Name => "MagickRelinquishMemory";

   function Acquire_Image_Info return System.Address
   with Import, Convention => C, External_Name => "AcquireImageInfo";

   function Destroy_Image_Info
     (Info : System.Address) return System.Address
   with Import, Convention => C, External_Name => "DestroyImageInfo";

   function Acquire_Exception_Info return System.Address
   with Import, Convention => C, External_Name => "AcquireExceptionInfo";

   function Destroy_Exception_Info
     (Info : System.Address) return System.Address
   with Import, Convention => C, External_Name => "DestroyExceptionInfo";

   function Mogrify_Image_Command
     (Image_Info : System.Address;
      Argc       : C.int;
      Argv       : System.Address;
      Metadata   : System.Address;
      Error_Info : System.Address) return C.unsigned
   with Import, Convention => C, External_Name => "MogrifyImageCommand";

   protected Wand_Initialization is
      procedure Ensure;
   private
      Initialized : Boolean := False;
   end Wand_Initialization;

   protected body Wand_Initialization is
      procedure Ensure is
      begin
         if not Initialized then
            Magick_Wand_Genesis;
            Initialized := True;
         end if;
      end Ensure;
   end Wand_Initialization;

   type Image_Information is record
      Valid          : Boolean := False;
      Format_Matched : Boolean := False;
      Frames         : Natural := 0;
      Width          : Natural := 0;
      Height         : Natural := 0;
   end record;

   function Bounded_Natural (Value : C.size_t) return Natural is
   begin
      if Value > C.size_t (Natural'Last) then
         return Natural'Last;
      end if;
      return Natural (Value);
   end Bounded_Natural;

   function File_Bytes (Path : String) return Natural is
      Size : constant Ada.Directories.File_Size := Stabbypossum_FS.Size (Path);
   begin
      if Size > Ada.Directories.File_Size (Natural'Last) then
         return Natural'Last;
      end if;
      return Natural (Size);
   exception
      when others =>
         return 0;
   end File_Bytes;

   function Inspect
     (Path : String;
      Kind : Policy.Image_Kind) return Image_Information
   is
      Wand       : System.Address := System.Null_Address;
      Path_C     : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Format_C   : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Discarded  : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Result     : Image_Information;
   begin
      Wand_Initialization.Ensure;
      Wand := New_Magick_Wand;
      if Wand = System.Null_Address then
         return Result;
      end if;

      Path_C := C_Strings.New_String (Path);
      if Magick_Ping_Image (Wand, Path_C) = 0 then
         C_Strings.Free (Path_C);
         Wand := Destroy_Magick_Wand (Wand);
         return Result;
      end if;
      C_Strings.Free (Path_C);
      Path_C := C_Strings.Null_Ptr;

      Format_C := Magick_Get_Image_Format (Wand);
      if Format_C /= C_Strings.Null_Ptr then
         Result.Format_Matched := Policy.Decoder_Format_Matches
           (Kind, C_Strings.Value (Format_C));
         Discarded := Magick_Relinquish_Memory (Format_C);
         pragma Unreferenced (Discarded);
         Format_C := C_Strings.Null_Ptr;
      end if;

      Result.Frames := Bounded_Natural (Magick_Get_Number_Images (Wand));
      Result.Width := Bounded_Natural (Magick_Get_Image_Width (Wand));
      Result.Height := Bounded_Natural (Magick_Get_Image_Height (Wand));
      Result.Valid := Result.Format_Matched
        and then Result.Frames > 0
        and then Policy.Dimensions_Allowed (Result.Width, Result.Height);
      Wand := Destroy_Magick_Wand (Wand);
      return Result;
   exception
      when others =>
         if Path_C /= C_Strings.Null_Ptr then
            C_Strings.Free (Path_C);
         end if;
         if Format_C /= C_Strings.Null_Ptr then
            Discarded := Magick_Relinquish_Memory (Format_C);
         end if;
         if Wand /= System.Null_Address then
            Wand := Destroy_Magick_Wand (Wand);
         end if;
         return (others => <>);
   end Inspect;

   function Number (Value : Natural) return String is
   begin
      return Ada.Strings.Fixed.Trim
        (Natural'Image (Value), Ada.Strings.Both);
   end Number;

   type Argument_Array is
     array (C.size_t range 0 .. 31) of aliased C_Strings.chars_ptr;
   pragma Convention (C, Argument_Array);

   function Run_Mogrify_Unchecked
     (Path        : String;
      Kind        : Policy.Image_Kind;
      Pass        : Natural;
      Compress    : Boolean;
      Resize      : Boolean) return Boolean
   is
      Args       : aliased Argument_Array := [others => C_Strings.Null_Ptr];
      Count      : Natural := 0;
      Image_Info : System.Address := System.Null_Address;
      Error_Info : System.Address := System.Null_Address;
      Metadata   : aliased C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Discarded  : C_Strings.chars_ptr := C_Strings.Null_Ptr;
      Status     : C.unsigned := 0;

      procedure Add (Value : String) is
      begin
         Args (C.size_t (Count)) := C_Strings.New_String (Value);
         Count := Count + 1;
      end Add;

      procedure Release_Arguments is
      begin
         if Count > 0 then
            for Index in 0 .. Count - 1 loop
               if Args (C.size_t (Index)) /= C_Strings.Null_Ptr then
                  C_Strings.Free (Args (C.size_t (Index)));
                  Args (C.size_t (Index)) := C_Strings.Null_Ptr;
               end if;
            end loop;
         end if;
      end Release_Arguments;
   begin
      Wand_Initialization.Ensure;
      Add ("mogrify");
      if Kind /= Policy.GIF_Image then
         Add ("-auto-orient");
      end if;
      Add ("-strip");

      if Resize then
         Add ("-resize");
         Add (Number (Policy.Resize_Percent) & "%");
      end if;

      case Kind is
         when Policy.JPEG_Image =>
            if Compress then
               Add ("-interlace");
               Add ("Plane");
               Add ("-sampling-factor");
               Add ("4:2:0");
               Add ("-quality");
               Add (Number (Policy.Compression_Quality (Kind, Pass)));
            end if;
         when Policy.PNG_Image =>
            if Compress then
               Add ("-define");
               Add ("png:compression-level=9");
               Add ("-define");
               Add ("png:compression-strategy=1");
            end if;
         when Policy.WebP_Image =>
            if Compress then
               Add ("-quality");
               Add (Number (Policy.Compression_Quality (Kind, Pass)));
               Add ("-define");
               Add ("webp:method=6");
            end if;
         when Policy.GIF_Image =>
            null;
         when Policy.Unsupported_Image =>
            Release_Arguments;
            return False;
      end case;

      Add ("--");
      Add (Path);

      Image_Info := Acquire_Image_Info;
      Error_Info := Acquire_Exception_Info;
      if Image_Info = System.Null_Address
        or else Error_Info = System.Null_Address
      then
         Release_Arguments;
         if Image_Info /= System.Null_Address then
            Image_Info := Destroy_Image_Info (Image_Info);
         end if;
         if Error_Info /= System.Null_Address then
            Error_Info := Destroy_Exception_Info (Error_Info);
         end if;
         return False;
      end if;

      Status := Mogrify_Image_Command
        (Image_Info,
         C.int (Count),
         Args'Address,
         Metadata'Address,
         Error_Info);
      if Metadata /= C_Strings.Null_Ptr then
         Discarded := Magick_Relinquish_Memory (Metadata);
         pragma Unreferenced (Discarded);
         Metadata := C_Strings.Null_Ptr;
      end if;
      Image_Info := Destroy_Image_Info (Image_Info);
      Error_Info := Destroy_Exception_Info (Error_Info);
      Release_Arguments;
      return Status /= 0;
   exception
      when others =>
         Release_Arguments;
         if Metadata /= C_Strings.Null_Ptr then
            Discarded := Magick_Relinquish_Memory (Metadata);
            Metadata := C_Strings.Null_Ptr;
         end if;
         if Image_Info /= System.Null_Address then
            Image_Info := Destroy_Image_Info (Image_Info);
         end if;
         if Error_Info /= System.Null_Address then
            Error_Info := Destroy_Exception_Info (Error_Info);
         end if;
         return False;
   end Run_Mogrify_Unchecked;

   function Run_Mogrify
     (Path        : String;
      Kind        : Policy.Image_Kind;
      Pass        : Natural;
      Compress    : Boolean;
      Resize      : Boolean) return Boolean
   is
      Root : constant String := Ada.Directories.Containing_Directory (Path);

      function Transform (Checked_Path : String) return Boolean is
      begin
         return Run_Mogrify_Unchecked
           (Checked_Path, Kind, Pass, Compress, Resize);
      end Transform;
   begin
      return Stabbypossum_FS.Transform_Private_File_Under
        (Root, Path, Transform'Access);
   end Run_Mogrify;

   function Accepted (Result : Optimization_Result) return Boolean is
   begin
      return Result.Status in Optimized | Preserved_Animated_GIF | Not_An_Image;
   end Accepted;

   procedure Log_Result
     (Path     : String;
      Result   : Optimization_Result;
      Event    : String;
      Reason   : String;
      Retry    : Boolean;
      Decision : String)
   is
   begin
      Stabbypossum_Log.Debug_XULF
        (Context => "media.image-optimization",
         Event   => Event,
         Reason  => Reason,
         File    => "src/helpers/stabbypossum_image_optimizer.adb",
         Line    => 1,
         Site    =>
           (if Event = "pass"
            then "xulf-7148ff59-427d-461a-8295-7c1bb30bea82"
            else "xulf-789256be-5028-4db8-a596-3743716a4955"),
         Extra   =>
           Stabbypossum_Log.Field ("action", "optimize-upload-image")
           & Stabbypossum_Log.Field ("media-path", Path)
           & Stabbypossum_Log.Field
             ("kind", Policy.Image_Kind'Image (Result.Kind))
           & Stabbypossum_Log.Field
             ("status", Optimization_Status'Image (Result.Status))
           & Stabbypossum_Log.Field ("decision", Decision)
           & Stabbypossum_Log.Field
             ("original-bytes", Integer (Result.Original_Bytes))
           & Stabbypossum_Log.Field ("final-bytes", Integer (Result.Final_Bytes))
           & Stabbypossum_Log.Field
             ("original-width", Integer (Result.Original_Width))
           & Stabbypossum_Log.Field
             ("original-height", Integer (Result.Original_Height))
           & Stabbypossum_Log.Field ("final-width", Integer (Result.Final_Width))
           & Stabbypossum_Log.Field
             ("final-height", Integer (Result.Final_Height))
           & Stabbypossum_Log.Field ("frame-count", Integer (Result.Frame_Count))
           & Stabbypossum_Log.Field
             ("resize-passes", Integer (Result.Resize_Passes))
           & Stabbypossum_Log.Field
             ("max-bytes", Integer (Policy.Max_Output_Bytes))
           & Stabbypossum_Log.Field
             ("max-pixels", Integer (Policy.Max_Image_Pixels))
           & Stabbypossum_Log.Field ("filename-preserved", "true")
           & Stabbypossum_Log.Field
             ("retry", (if Retry then "true" else "false")),
         Required_Fields =>
           "action,media-path,kind,status,decision,original-bytes,final-bytes,"
           & "original-width,original-height,final-width,final-height,"
           & "frame-count,resize-passes,max-bytes,max-pixels,"
           & "filename-preserved,retry");
   end Log_Result;

   function Optimize_In_Place
     (Path              : String;
      Original_Filename : String) return Optimization_Result
   is
      Result : Optimization_Result;
      Root   : constant String := Ada.Directories.Containing_Directory (Path);
      Initial : Image_Information;
   begin
      Result.Kind := Policy.Kind_From_Filename (Original_Filename);
      if Result.Kind = Policy.Unsupported_Image then
         Result.Status := Not_An_Image;
         Log_Result
           (Path, Result, "complete", "non-image-attachment", False, "skip");
         return Result;
      end if;

      Result.Original_Bytes := File_Bytes (Path);
      Result.Final_Bytes := Result.Original_Bytes;
      if not Stabbypossum_FS.Path_Allowed (Root, Path)
        or else not Policy.Magic_Matches
          (Result.Kind, Stabbypossum_FS.Read_Raw_Prefix_Under (Root, Path, 16))
      then
         Result.Status := Invalid_Image;
         Log_Result
           (Path, Result, "complete", "file-magic-mismatch", False, "reject");
         return Result;
      end if;

      Initial := Inspect (Path, Result.Kind);
      Result.Original_Width := Initial.Width;
      Result.Original_Height := Initial.Height;
      Result.Final_Width := Initial.Width;
      Result.Final_Height := Initial.Height;
      Result.Frame_Count := Initial.Frames;
      if not Initial.Valid then
         Result.Status := Invalid_Image;
         Log_Result
           (Path, Result, "complete", "decoder-format-mismatch", False, "reject");
         return Result;
      elsif Result.Kind = Policy.GIF_Image and then Initial.Frames > 1 then
         Result.Status := Preserved_Animated_GIF;
         Log_Result
           (Path, Result, "complete", "animated-gif-excluded", False, "preserve");
         return Result;
      end if;

      if not Run_Mogrify
        (Path, Result.Kind, 0, Compress => False, Resize => False)
      then
         Result.Status := Processing_Failed;
         Log_Result
           (Path, Result, "complete", "initial-mogrify-failed", False, "reject");
         return Result;
      end if;

      declare
         Stripped : constant Image_Information := Inspect (Path, Result.Kind);
         Decision : Policy.Optimization_Decision;
      begin
         Result.Final_Bytes := File_Bytes (Path);
         Result.Final_Width := Stripped.Width;
         Result.Final_Height := Stripped.Height;
         Result.Frame_Count := Stripped.Frames;
         Decision := Policy.Decide
           (Result.Kind,
            Stripped.Valid and then Stripped.Format_Matched,
            Stripped.Frames,
            Result.Final_Bytes,
            Result.Resize_Passes);

         if Decision = Policy.Accept_Image then
            Result.Status := Optimized;
            Log_Result
              (Path, Result, "complete", "metadata-stripped-size-within-target",
               False, "accept-without-reduction");
            return Result;
         elsif Decision /= Policy.Resize_Again then
            Result.Status := Processing_Failed;
            Log_Result
              (Path, Result, "complete", "post-strip-validation-failed", False,
               "reject");
            return Result;
         end if;
      end;

      Log_Result
        (Path, Result, "pass", "size-above-target", True, "compress");
      if not Run_Mogrify
        (Path, Result.Kind, 0, Compress => True, Resize => False)
      then
         Result.Status := Processing_Failed;
         Log_Result
           (Path, Result, "complete", "compression-mogrify-failed", False,
            "reject");
         return Result;
      end if;

      loop
         declare
            Current : constant Image_Information := Inspect (Path, Result.Kind);
            Decision : Policy.Optimization_Decision;
         begin
            Result.Final_Bytes := File_Bytes (Path);
            Result.Final_Width := Current.Width;
            Result.Final_Height := Current.Height;
            Result.Frame_Count := Current.Frames;
            Decision := Policy.Decide
              (Result.Kind,
               Current.Valid and then Current.Format_Matched,
               Current.Frames,
               Result.Final_Bytes,
               Result.Resize_Passes);

            case Decision is
               when Policy.Accept_Image =>
                  Result.Status := Optimized;
                  Log_Result
                    (Path, Result, "complete", "size-target-met", False, "accept");
                  return Result;
               when Policy.Preserve_Animated_GIF =>
                  Result.Status := Processing_Failed;
                  Log_Result
                    (Path, Result, "complete", "animation-state-changed", False,
                     "reject");
                  return Result;
               when Policy.Reject_Image =>
                  Result.Status := Size_Target_Failed;
                  Log_Result
                    (Path, Result, "complete", "size-target-unreachable", False,
                     "reject");
                  return Result;
               when Policy.Resize_Again =>
                  Result.Resize_Passes := Result.Resize_Passes + 1;
                  Log_Result
                    (Path, Result, "pass", "size-above-target", True, "resize");
                  if not Run_Mogrify
                    (Path,
                     Result.Kind,
                     Result.Resize_Passes,
                     Compress => True,
                     Resize => True)
                  then
                     Result.Status := Processing_Failed;
                     Log_Result
                       (Path, Result, "complete", "resize-mogrify-failed", False,
                        "reject");
                     return Result;
                  end if;
            end case;
         end;
      end loop;
   exception
      when Error : others =>
         Result.Status := Processing_Failed;
         Log_Result
           (Path,
            Result,
            "complete",
            "optimizer-exception-" & Ada.Exceptions.Exception_Name (Error),
            False,
            "reject");
         return Result;
   end Optimize_In_Place;
end Stabbypossum_Image_Optimizer;
