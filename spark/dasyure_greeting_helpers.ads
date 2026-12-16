package Dasyure_Greeting_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Default_Template_Marker : constant String :=
     "%instance_default_greeting%";
   Default_About : constant String :=
     "Dasyure is a lightweight Fediverse server written in Ada/SPARK. "
     & "It communicates through ActivityPub.";
   Max_Description_Length : constant Positive := 700;

   function Description_Within_Limit (Value : String) return Boolean
     with
       Global => null,
       Post =>
         Description_Within_Limit'Result =
           (Value'Length <= Max_Description_Length);

   function Show_Admin_Profile
     (Viewer_UID, Admin_Account : String) return Boolean
     with
       Global => null,
       Post =>
         Show_Admin_Profile'Result =
           (Viewer_UID'Length = 0 and then Admin_Account'Length > 0);

   function Show_Dashboard (Viewer_UID : String) return Boolean
     with
       Global => null,
       Post => Show_Dashboard'Result = (Viewer_UID'Length > 0);

   --  Generated greetings from older Dasyure, Stabbypossum and snac
   --  layouts must follow the
   --  maintained bundled page after an upgrade. A genuinely custom document
   --  remains an override.
   function Use_Bundled_Template (Template : String) return Boolean
     with Global => null;
end Dasyure_Greeting_Helpers;
