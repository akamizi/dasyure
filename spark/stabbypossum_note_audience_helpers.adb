package body Stabbypossum_Note_Audience_Helpers
  with SPARK_Mode
is
   function Scope_Is_Private (Scope : String) return Boolean is
   begin
      return Scope = "mentioned" or else Scope = "followers";
   end Scope_Is_Private;

   function Parent_Public_Bucket
     (Scope            : String;
      Parent_Public_To : Boolean;
      Parent_Public_CC : Boolean) return Audience_Bucket
   is
   begin
      if Scope = "mentioned" or else Scope = "followers" then
         return Audience_None;
      elsif Parent_Public_To then
         return Audience_To;
      elsif Parent_Public_CC then
         return Audience_CC;
      else
         return Audience_None;
      end if;
   end Parent_Public_Bucket;

   function Default_Public_Bucket (Scope : String) return Audience_Bucket is
   begin
      if Scope = "public" then
         return Audience_To;
      elsif Scope = "unlisted" then
         return Audience_CC;
      else
         return Audience_None;
      end if;
   end Default_Public_Bucket;

   function Default_Followers_Bucket (Scope : String) return Audience_Bucket is
   begin
      if Scope = "public" then
         return Audience_CC;
      elsif Scope = "followers" then
         return Audience_To;
      else
         return Audience_None;
      end if;
   end Default_Followers_Bucket;

   function Mention_Bucket
     (Scope         : String;
      Already_In_To : Boolean) return Audience_Bucket
   is
   begin
      if Scope = "mentioned" then
         return Audience_To;
      elsif Already_In_To then
         return Audience_None;
      else
         return Audience_CC;
      end if;
   end Mention_Bucket;
end Stabbypossum_Note_Audience_Helpers;
