package body Stabbypossum_Follow_Maturity_Helpers
  with SPARK_Mode
is
   function Gate_Enabled (Disabled_By_User : Boolean) return Boolean is
   begin
      return not Disabled_By_User;
   end Gate_Enabled;

   function Classify_Status (Status : Integer) return Fetch_Disposition is
   begin
      if Status in 200 .. 299 then
         return Fetch_OK;
      elsif Status = 0
        or else Status = 408
        or else Status = 425
        or else Status = 429
        or else Status in 500 .. 599
      then
         return Fetch_Transient_Failure;
      else
         return Fetch_Final_Failure;
      end if;
   end Classify_Status;

   function Is_Authored_Content_Create
     (Expected_Actor : String;
      Activity_Type  : String;
      Activity_Actor : String;
      Object_Type    : String;
      Object_ID      : String;
      Attributed_To  : String) return Boolean
   is
   begin
      return Expected_Actor /= ""
        and then Activity_Type = "Create"
        and then Activity_Actor = Expected_Actor
        and then Object_ID /= ""
        and then Attributed_To = Expected_Actor
        and then
          (Object_Type = "Note"
           or else Object_Type = "Article"
           or else Object_Type = "Page"
           or else Object_Type = "Question");
   end Is_Authored_Content_Create;

   function Add_Qualifying_Post
     (Current : Authored_Post_Count) return Authored_Post_Count
   is
   begin
      if Current = Required_Authored_Posts then
         return Current;
      else
         return Current + 1;
      end if;
   end Add_Qualifying_Post;

   function Decide
     (Count                 : Authored_Post_Count;
      Had_Transient_Failure : Boolean) return Maturity_Decision
   is
   begin
      if Count = Required_Authored_Posts then
         return Eligible;
      elsif Had_Transient_Failure then
         return Retry;
      else
         return Insufficient;
      end if;
   end Decide;
end Stabbypossum_Follow_Maturity_Helpers;
