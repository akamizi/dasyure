package Stabbypossum_Note_Audience_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Audience_Bucket is
     (Audience_None,
      Audience_To,
      Audience_CC);

   function Scope_Is_Private (Scope : String) return Boolean
   with
     Global => null,
     Post =>
       Scope_Is_Private'Result =
         (Scope = "mentioned" or else Scope = "followers");

   function Parent_Public_Bucket
     (Scope            : String;
      Parent_Public_To : Boolean;
      Parent_Public_CC : Boolean) return Audience_Bucket
   with
     Global => null,
     Post =>
       (if Scope = "mentioned" or else Scope = "followers" then
          Parent_Public_Bucket'Result = Audience_None
        elsif Parent_Public_To then
          Parent_Public_Bucket'Result = Audience_To
        elsif Parent_Public_CC then
          Parent_Public_Bucket'Result = Audience_CC
        else
          Parent_Public_Bucket'Result = Audience_None);

   function Default_Public_Bucket (Scope : String) return Audience_Bucket
   with
     Global => null,
     Post =>
       (if Scope = "public" then
          Default_Public_Bucket'Result = Audience_To
        elsif Scope = "unlisted" then
          Default_Public_Bucket'Result = Audience_CC
        else
          Default_Public_Bucket'Result = Audience_None);

   function Default_Followers_Bucket (Scope : String) return Audience_Bucket
   with
     Global => null,
     Post =>
       (if Scope = "public" then
          Default_Followers_Bucket'Result = Audience_CC
        elsif Scope = "followers" then
          Default_Followers_Bucket'Result = Audience_To
        else
          Default_Followers_Bucket'Result = Audience_None);

   function Mention_Bucket
     (Scope         : String;
      Already_In_To : Boolean) return Audience_Bucket
   with
     Global => null,
     Post =>
       (if Scope = "mentioned" then
          Mention_Bucket'Result = Audience_To
        elsif Already_In_To then
          Mention_Bucket'Result = Audience_None
        else
          Mention_Bucket'Result = Audience_CC);
end Stabbypossum_Note_Audience_Helpers;
